const std = @import("std");
const c = @import("../c.zig").bindings;
const Session = @import("session.zig");
const types = @import("types.zig");
const importer = @import("import.zig");
const LogSource = @import("log_source.zig");
const px4 = @import("importers/px4_ulog.zig");
const horizon = @import("horizon.zig");
const Ui = @This();

stick_path: [4096:0]u8 = @splat(0),
airspeed_path: [4096:0]u8 = @splat(0),
log_path: [4096:0]u8 = @splat(0),
topic_filter: [128:0]u8 = @splat(0),
has_data: bool = false,
log_source: LogSource = .{},

pub fn deinit(self: *Ui, allocator: std.mem.Allocator) void {
    self.log_source.deinit(allocator);
}
pub fn setLogPath(self: *Ui, path: []const u8) void {
    const len = @min(path.len, self.log_path.len - 1);
    @memcpy(self.log_path[0..len], path[0..len]);
    self.log_path[len] = 0;
}

fn drawLog(self: *Ui, session: *Session, io: std.Io) void {
    c.ImGui_TextUnformatted("Native ULog (closed, stable logs; scanning blocks the UI)");
    _ = c.ImGui_InputText("ULog path", &self.log_path, self.log_path.len, 0);
    if (c.ImGui_Button("Inspect log")) _ = self.log_source.inspect(io, session.allocator, std.mem.sliceTo(&self.log_path, 0));
    var buffer: [1024]u8 = undefined;
    if (self.log_source.active_path) |path| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Active single-log import: {s}", .{path}) catch "Active ULog (long path)") else c.ImGui_TextUnformatted("Active source: CSV/mixed, unloaded, or not a single-log import");
    inline for (types.kinds) |kind| {
        if (@field(session, @tagName(kind))) |stream| {
            c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Loaded {s}: {d} samples", .{ @tagName(kind), stream.samples.len }) catch unreachable);
        }
    }
    if (c.ImGui_CollapsingHeader("ULog catalog and stream selection", 0)) {
        if (self.log_source.catalog) |*catalog| {
            c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Inspected (pending): {s}", .{catalog.path}) catch "Inspected log (long path)");
            _ = c.ImGui_InputText("Topic name filter", &self.topic_filter, self.topic_filter.len, 0);
            _ = c.ImGui_Checkbox("Has data only", &self.has_data);
            if (c.ImGui_BeginChild("Topic instances", .{ .x = 0, .y = 180 }, 0, 0)) {
                for (catalog.topics.items, 0..) |topic, i| {
                    if (self.has_data and topic.records == 0) continue;
                    if (std.mem.indexOf(u8, topic.name, std.mem.sliceTo(&self.topic_filter, 0)) == null) continue;
                    var profile_label: []const u8 = "no overlay profile";
                    inline for (types.kinds) |kind| {
                        if (px4.compatible(kind, catalog, i)) profile_label = @tagName(kind) ++ " compatible";
                    }
                    c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "{s}/{d}: {d} records{s}; time {any}..{any}; {s}", .{ topic.name, topic.multi_id, topic.records, if (topic.records == 0) " (subscribed, no data)" else "", topic.first_timestamp, topic.last_timestamp, if (topic.layout_failure) |err| @errorName(err) else profile_label }) catch "Topic (long name)");
                    for (topic.subscription_ids.items) |id| {
                        c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "  subscription ID {d}", .{id}) catch unreachable);
                    }
                }
            }
            c.ImGui_EndChild();
            if (c.ImGui_CollapsingHeader("Format definitions (not topic instances)", 0)) {
                for (catalog.schemas.items) |schema| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "{s}", .{schema.definition}) catch "Definition too long to display");
            }
            inline for (types.kinds) |kind| {
                const selected = &@field(self.log_source.selection, @tagName(kind));
                const preview = if (selected.*) |id| std.fmt.bufPrintZ(&buffer, "Instance {d}", .{id}) catch unreachable else "None";
                if (c.ImGui_BeginCombo(@tagName(kind) ++ " instance", preview, 0)) {
                    if (c.ImGui_SelectableEx("None", selected.* == null, 0, .{ .x = 0, .y = 0 })) selected.* = null;
                    for (catalog.topics.items, 0..) |topic, i| {
                        if (!px4.compatible(kind, catalog, i)) continue;
                        const label = std.fmt.bufPrintZ(&buffer, "{s}/{d} ({d} records)", .{ topic.name, topic.multi_id, topic.records }) catch unreachable;
                        if (c.ImGui_SelectableEx(label, selected.* == topic.multi_id, 0, .{ .x = 0, .y = 0 })) selected.* = topic.multi_id;
                    }
                    c.ImGui_EndCombo();
                }
            }
            if (c.ImGui_Button("Import selected telemetry")) _ = self.log_source.importSelected(io, session);
            for (catalog.warnings.items) |warning| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Warning: {s}, byte {d}, {d} occurrences", .{ @tagName(warning.kind), warning.offset, warning.occurrences }) catch unreachable);
            if (catalog.suppressed_warnings > 0) c.ImGui_TextUnformatted("Additional warnings suppressed by storage limit");
            c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Containers I/M/P/Q/L/C/S/O: {d}/{d}/{d}/{d}/{d}/{d}/{d}/{d}; dropout total {d} ms (no timeline invalidation)", .{ catalog.counts['I'], catalog.counts['M'], catalog.counts['P'], catalog.counts['Q'], catalog.counts['L'], catalog.counts['C'], catalog.counts['S'], catalog.counts['O'], catalog.dropout_duration_ms }) catch unreachable);
        }
    }
    if (c.ImGui_Button("Unload telemetry")) {
        inline for (types.kinds) |kind| session.unload(kind);
        self.log_source.clearProvenance(session.allocator);
    }
    c.ImGui_TextUnformatted(std.mem.sliceTo(&self.log_source.message, 0));
}

pub fn setPath(self: *Ui, comptime sticks: bool, path: []const u8) void {
    const buffer = if (sticks) &self.stick_path else &self.airspeed_path;
    const len = @min(path.len, buffer.len - 1);
    @memcpy(buffer[0..len], path[0..len]);
    buffer[len] = 0;
}

pub fn drawControls(self: *Ui, session: *Session, io: std.Io) void {
    c.ImGui_Separator();
    self.drawLog(session, io);
    if (c.ImGui_CollapsingHeader("CSV migration controls", 0)) {
        c.ImGui_TextUnformatted("Telemetry CSVs (export both from the same log)");
        _ = c.ImGui_InputText("Sticks CSV", &self.stick_path, self.stick_path.len, 0);
        if (c.ImGui_Button("Load sticks")) {
            if (importer.load(session, .sticks, .px4_csv, io, std.mem.sliceTo(&self.stick_path, 0))) self.log_source.clearProvenance(session.allocator);
        }
        c.ImGui_SameLine();
        if (c.ImGui_Button("Unload sticks")) {
            session.unload(.sticks);
            self.log_source.clearProvenance(session.allocator);
        }
        if (session.sticks) |stream| summary(types.Sticks, stream, session.origin_us);
        _ = c.ImGui_InputText("Airspeed CSV", &self.airspeed_path, self.airspeed_path.len, 0);
        if (c.ImGui_Button("Load airspeed")) {
            if (importer.load(session, .airspeed, .px4_csv, io, std.mem.sliceTo(&self.airspeed_path, 0))) self.log_source.clearProvenance(session.allocator);
        }
        c.ImGui_SameLine();
        if (c.ImGui_Button("Unload airspeed")) {
            session.unload(.airspeed);
            self.log_source.clearProvenance(session.allocator);
        }
        if (session.airspeed) |stream| summary(f32, stream, session.origin_us);
    }
    const previous = session.offset_seconds;
    _ = c.ImGui_InputDoubleEx("Offset (s)", &session.offset_seconds, 0, 0, "%.3f", 0);
    if (!std.math.isFinite(session.offset_seconds)) session.offset_seconds = previous;
    inline for (.{ .{ "-1 s", -1.0 }, .{ "-0.01 s", -0.01 }, .{ "+0.01 s", 0.01 }, .{ "+1 s", 1.0 } }) |button| {
        if (c.ImGui_Button(button[0])) {
            const next = session.offset_seconds + button[1];
            if (std.math.isFinite(next)) session.offset_seconds = next;
        }
        c.ImGui_SameLine();
    }
    if (c.ImGui_Button("Reset offset")) session.offset_seconds = 0;
    c.ImGui_TextUnformatted("Positive offset shows later telemetry. Source changes reset offset.");
    c.ImGui_TextUnformatted(std.mem.sliceTo(&session.message, 0));
}

fn summary(comptime T: type, stream: types.Stream(T), origin: u64) void {
    var buffer: [256]u8 = undefined;
    const first: f64 = @floatFromInt(stream.samples[0].timestamp_us - origin);
    const last: f64 = @floatFromInt(stream.samples[stream.samples.len - 1].timestamp_us - origin);
    c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "{d} samples; range {d:.3}..{d:.3} s", .{ stream.samples.len, first / 1e6, last / 1e6 }) catch unreachable);
    c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Active: {s}", .{std.fs.path.basename(stream.path)}) catch "Active source (long filename)");
}

pub fn drawOverlay(snapshot: types.Snapshot) void {
    c.ImGui_SetNextWindowPos(.{ .x = 570, .y = 24 }, c.ImGuiCond_FirstUseEver);
    c.ImGui_SetNextWindowSize(.{ .x = 420, .y = 640 }, c.ImGuiCond_FirstUseEver);
    if (c.ImGui_Begin("Telemetry overlay", null, 0)) {
        switch (snapshot.sticks) {
            .available => |sticks| {
                c.ImGui_TextUnformatted("Mode 2: yaw/throttle       roll/pitch");
                stick(sticks.yaw, sticks.throttle * 2 - 1);
                c.ImGui_SameLine();
                stick(sticks.roll, -sticks.pitch);
            },
            .unavailable => |reason| missing("Sticks", reason),
        }
        switch (snapshot.airspeed) {
            .available => |speed| {
                var buffer: [96]u8 = undefined;
                c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Indicated airspeed: {d:.2} m/s", .{speed}) catch unreachable);
            },
            .unavailable => |reason| missing("Airspeed", reason),
        }
        var buffer: [256]u8 = undefined;
        attitudeIndicator(snapshot.attitude);
        switch (snapshot.attitude) {
            .available => |v| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Roll {d:.1} / Pitch {d:.1} / Yaw {d:.1} deg", .{ v.roll * 180 / std.math.pi, v.pitch * 180 / std.math.pi, v.yaw * 180 / std.math.pi }) catch unreachable),
            .unavailable => |reason| missing("Attitude", reason),
        }
        switch (snapshot.altitude) {
            .available => |v| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Altitude (AMSL): {d:.1} m", .{v.amsl_m}) catch unreachable),
            .unavailable => |reason| missing("Altitude", reason),
        }
        switch (snapshot.ground_speed) {
            .available => |v| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Ground speed: {d:.2} m/s", .{v}) catch unreachable),
            .unavailable => |reason| missing("Ground speed", reason),
        }
        switch (snapshot.battery) {
            .available => |v| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Battery: {d:.2} V / {d:.2} A / {d:.0}%", .{ v.voltage_v, v.current_a, v.remaining * 100 }) catch unreachable),
            .unavailable => |reason| missing("Battery", reason),
        }
        switch (snapshot.flight_mode) {
            .available => |v| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Mode: {s} ({d}) / {s} ({d})", .{ types.flightModeName(v.nav_state), v.nav_state, types.armingStateName(v.arming_state), v.arming_state }) catch unreachable),
            .unavailable => |reason| missing("Flight mode", reason),
        }
    }
    c.ImGui_End();
}

fn missing(label: []const u8, reason: types.Reason) void {
    var buffer: [128]u8 = undefined;
    c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "{s}: No telemetry ({s})", .{ label, @tagName(reason) }) catch unreachable);
}

fn screen(center: c.ImVec2, point: horizon.Point) c.ImVec2 {
    return .{ .x = center.x + point.x, .y = center.y + point.y };
}

fn attitudeIndicator(result: types.Result(types.Attitude)) void {
    c.ImGui_TextUnformatted("Attitude / artificial horizon");
    const p = c.ImGui_GetCursorScreenPos();
    const draw = c.ImGui_GetWindowDrawList();
    const end: c.ImVec2 = .{ .x = p.x + horizon.width, .y = p.y + horizon.height };
    const center: c.ImVec2 = .{ .x = p.x + horizon.width / 2, .y = p.y + horizon.height / 2 };
    c.ImDrawList_PushClipRect(draw, p, end, true);
    if (result == .available) {
        const v = result.available;
        c.ImDrawList_AddRectFilled(draw, p, end, 0xffb87932);
        const ground = horizon.ground(v.roll, v.pitch);
        var points: [8]c.ImVec2 = undefined;
        for (ground.points[0..ground.len], 0..) |point, i| points[i] = screen(center, point);
        if (ground.len >= 3) c.ImDrawList_AddConvexPolyFilled(draw, &points, @intCast(ground.len), 0xff365f8b);
        // Long horizon line is scissored to the instrument rectangle.
        c.ImDrawList_AddLine(draw, screen(center, horizon.transform(.{ .x = -400, .y = 0 }, v.roll, v.pitch)), screen(center, horizon.transform(.{ .x = 400, .y = 0 }, v.roll, v.pitch)), 0xffffffff);
        var degrees: i32 = -80;
        while (degrees <= 80) : (degrees += 10) {
            if (degrees == 0) continue;
            const y = -@as(f32, @floatFromInt(degrees)) * horizon.pixels_per_degree;
            const half: f32 = if (@mod(degrees, 20) == 0) 32 else 20;
            c.ImDrawList_AddLine(draw, screen(center, horizon.transform(.{ .x = -half, .y = y }, v.roll, v.pitch)), screen(center, horizon.transform(.{ .x = half, .y = y }, v.roll, v.pitch)), 0xffeeeeee);
            var label: [16]u8 = undefined;
            const text = std.fmt.bufPrintZ(&label, "{d}", .{degrees}) catch unreachable;
            c.ImDrawList_AddText(draw, screen(center, horizon.transform(.{ .x = half + 6, .y = y - 6 }, v.roll, v.pitch)), 0xffffffff, text);
        }
        // Fixed bank scale; pointer rotates with the horizon.
        for ([_]f32{ -60, -45, -30, -20, -10, 0, 10, 20, 30, 45, 60 }) |degrees_bank| {
            const angle = degrees_bank * (std.math.pi / 180.0);
            const inner: f32 = if (@mod(@as(i32, @intFromFloat(degrees_bank)), 30) == 0) 72 else 78;
            c.ImDrawList_AddLine(draw, screen(center, .{ .x = @sin(angle) * inner, .y = -@cos(angle) * inner }), screen(center, .{ .x = @sin(angle) * 87, .y = -@cos(angle) * 87 }), 0xffffffff);
        }
        const pointer = [_]c.ImVec2{
            screen(center, horizon.transform(.{ .x = 0, .y = -70 }, v.roll, 0)),
            screen(center, horizon.transform(.{ .x = 5, .y = -61 }, v.roll, 0)),
            screen(center, horizon.transform(.{ .x = -5, .y = -61 }, v.roll, 0)),
        };
        c.ImDrawList_AddConvexPolyFilled(draw, &pointer, pointer.len, 0xff40eaff);
        // Aircraft stays fixed: wings and center reference, independent of yaw.
        c.ImDrawList_AddRectFilled(draw, .{ .x = center.x - 55, .y = center.y - 2 }, .{ .x = center.x - 15, .y = center.y + 2 }, 0xff40eaff);
        c.ImDrawList_AddRectFilled(draw, .{ .x = center.x + 15, .y = center.y - 2 }, .{ .x = center.x + 55, .y = center.y + 2 }, 0xff40eaff);
        c.ImDrawList_AddCircle(draw, center, 6, 0xff40eaff);
        c.ImDrawList_AddCircleFilled(draw, center, 2, 0xff40eaff, 12);
    } else {
        c.ImDrawList_AddRectFilled(draw, p, end, 0xff252525);
        c.ImDrawList_AddLine(draw, p, end, 0xff5555dd);
        c.ImDrawList_AddLine(draw, .{ .x = p.x, .y = end.y }, .{ .x = end.x, .y = p.y }, 0xff5555dd);
        c.ImDrawList_AddText(draw, .{ .x = p.x + 70, .y = center.y - 8 }, 0xffffffff, "ATTITUDE UNAVAILABLE");
    }
    c.ImDrawList_PopClipRect(draw);
    c.ImDrawList_AddRect(draw, p, end, 0xff999999);
    c.ImGui_Dummy(.{ .x = horizon.width, .y = horizon.height });
}

fn stick(x: f32, y: f32) void {
    const p = c.ImGui_GetCursorScreenPos();
    const draw = c.ImGui_GetWindowDrawList();
    const center: c.ImVec2 = .{ .x = p.x + 70, .y = p.y + 70 };
    c.ImDrawList_AddRect(draw, p, .{ .x = p.x + 140, .y = p.y + 140 }, 0xff999999);
    c.ImDrawList_AddLine(draw, .{ .x = center.x, .y = p.y }, .{ .x = center.x, .y = p.y + 140 }, 0xff555555);
    c.ImDrawList_AddLine(draw, .{ .x = p.x, .y = center.y }, .{ .x = p.x + 140, .y = center.y }, 0xff555555);
    c.ImDrawList_AddCircleFilled(draw, .{ .x = center.x + std.math.clamp(x, -1, 1) * 62, .y = center.y - std.math.clamp(y, -1, 1) * 62 }, 7, 0xff70df70, 20);
    c.ImGui_Dummy(.{ .x = 140, .y = 140 });
}
