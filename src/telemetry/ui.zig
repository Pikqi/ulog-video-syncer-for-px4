const std = @import("std");
const c = @import("../c.zig").bindings;
const Session = @import("session.zig");
const types = @import("types.zig");
const LogSource = @import("log_source.zig");
const px4 = @import("importers/px4_ulog.zig");
const horizon = @import("horizon.zig");
const path_view = @import("path.zig");
const summary = @import("summary.zig");
const Ui = @This();

log_path: [4096:0]u8 = @splat(0),
topic_filter: [128:0]u8 = @splat(0),
has_data: bool = false,
log_source: LogSource = .{},
/// Last drawn overlay size, used to resize the window on UI scale changes.
overlay_size: c.ImVec2 = .{ .x = 0, .y = 0 },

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
    if (self.log_source.active_path) |path| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Active single-log import: {s}", .{path}) catch "Active ULog (long path)") else c.ImGui_TextUnformatted("Active source: unloaded or not imported");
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

pub fn drawControls(self: *Ui, session: *Session, io: std.Io) void {
    c.ImGui_Separator();
    self.drawLog(session, io);
    const previous = session.offset_seconds;
    _ = c.ImGui_InputDoubleEx("Offset (s)", &session.offset_seconds, 0, 0, "%.3f", 0);
    if (!std.math.isFinite(session.offset_seconds)) session.offset_seconds = previous;
    inline for (.{ .{ "-1 s", -1.0 }, .{ "-0.1 s", -0.1 }, .{ "+0.1 s", 0.1 }, .{ "+1 s", 1.0 } }) |button| {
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

pub fn drawOverlay(self: *Ui, session: *const Session, snapshot: types.Snapshot, scale_ratio: f32) void {
    const scale = c.ImGui_GetStyle().*.FontScaleMain;
    if (scale_ratio != 1) {
        c.ImGui_SetNextWindowSize(.{ .x = self.overlay_size.x * scale_ratio, .y = self.overlay_size.y * scale_ratio }, c.ImGuiCond_Always);
    }
    c.ImGui_SetNextWindowPos(.{ .x = 570 * scale, .y = 24 * scale }, c.ImGuiCond_FirstUseEver);
    c.ImGui_SetNextWindowSize(.{ .x = 420 * scale, .y = 640 * scale }, c.ImGuiCond_FirstUseEver);
    if (c.ImGui_Begin("Telemetry overlay", null, 0)) {
        self.overlay_size = c.ImGui_GetWindowSize();
        switch (snapshot.sticks) {
            .available => |sticks| {
                c.ImGui_TextUnformatted("Mode 2: yaw/throttle       roll/pitch");
                stick(sticks.yaw, sticks.throttle * 2 - 1);
                c.ImGui_SameLine();
                stick(sticks.roll, sticks.pitch);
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
        flightPath(session, snapshot.position);
        flightSummary(session);
    }
    c.ImGui_End();
}

fn flightSummary(session: *const Session) void {
    const sources: types.Sources = .{
        .sticks = session.sticks,
        .airspeed = session.airspeed,
        .attitude = session.attitude,
        .altitude = session.altitude,
        .position = session.position,
        .ground_speed = session.ground_speed,
        .battery = session.battery,
        .flight_mode = session.flight_mode,
        .vibration = session.vibration,
    };
    const value = summary.calculate(&sources);
    c.ImGui_Separator();
    c.ImGui_TextUnformatted("Flight summary");
    var buffer: [256]u8 = undefined;
    if (value.duration_s) |v| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Duration: {d:.1} s", .{v}) catch unreachable) else c.ImGui_TextUnformatted("Duration: unavailable");
    if (value.distance_m) |v| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "GPS distance: {d:.1} m", .{v}) catch unreachable);
    if (value.altitude_min_m != null) c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Altitude: {d:.1} .. {d:.1} m AMSL", .{ value.altitude_min_m.?, value.altitude_max_m.? }) catch unreachable);
    if (value.peak_ground_speed_m_s) |v| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Peak ground speed: {d:.2} m/s", .{v}) catch unreachable);
    if (value.peak_airspeed_m_s) |v| c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Peak indicated airspeed: {d:.2} m/s", .{v}) catch unreachable);
    if (value.battery_min_remaining != null) c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "Battery remaining: {d:.0}% .. {d:.0}%", .{ value.battery_min_remaining.? * 100, value.battery_max_remaining.? * 100 }) catch unreachable);
}

fn flightPath(session: *const Session, current: types.Result(types.Position)) void {
    c.ImGui_Separator();
    c.ImGui_TextUnformatted("Flight path (local view)");
    const p = c.ImGui_GetCursorScreenPos();
    const width: f32 = 380;
    const height: f32 = 220;
    const end: c.ImVec2 = .{ .x = p.x + width, .y = p.y + height };
    const draw = c.ImGui_GetWindowDrawList();
    c.ImDrawList_AddRectFilled(draw, p, end, 0xff20252a);
    if (session.position == null) {
        c.ImDrawList_AddText(draw, .{ .x = p.x + 110, .y = p.y + 100 }, 0xffffffff, "GPS path unavailable");
        c.ImGui_Dummy(.{ .x = width, .y = height });
        return;
    }
    const stream = session.position.?;
    const b = path_view.bounds(stream.samples) orelse {
        c.ImDrawList_AddText(draw, .{ .x = p.x + 110, .y = p.y + 100 }, 0xffffffff, "No valid GPS samples");
        c.ImGui_Dummy(.{ .x = width, .y = height });
        return;
    };
    var previous: ?c.ImVec2 = null;
    for (stream.samples) |sample| {
        if (!sample.valid) {
            previous = null;
            continue;
        }
        const q = path_view.project(sample.value, b, width, height, 10);
        const point: c.ImVec2 = .{ .x = p.x + q.x, .y = p.y + q.y };
        if (previous) |old| c.ImDrawList_AddLine(draw, old, point, 0xff55b9ff);
        previous = point;
    }
    if (current == .available) {
        const q = path_view.project(current.available, b, width, height, 10);
        const point: c.ImVec2 = .{ .x = p.x + q.x, .y = p.y + q.y };
        c.ImDrawList_AddCircleFilled(draw, point, 5, 0xff40eaff, 16);
    }
    c.ImDrawList_AddRect(draw, p, end, 0xff999999);
    c.ImGui_Dummy(.{ .x = width, .y = height });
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
