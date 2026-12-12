const std = @import("std");
const c = @import("../c.zig").bindings;
const Session = @import("session.zig");
const types = @import("types.zig");
const LogSource = @import("log_source.zig");
const horizon = @import("horizon.zig");
const path_view = @import("path.zig");
const summary = @import("summary.zig");
const Ui = @This();

/// The ULog row: path field, Open and the active log. `log_path` is owned by
/// the caller (the workspace); returns true when Open asks to import it.
fn drawLog(session: *const Session, source: *const LogSource, log_path: *[4096:0]u8) bool {
    _ = c.ImGui_InputText("ULog path", log_path, log_path.len, 0);
    const open = c.ImGui_Button("Open##ulog");
    var buffer: [1024]u8 = undefined;
    if (source.active_path) |path| {
        c.ImGui_TextUnformatted(std.mem.printSentinel(&buffer, "Active: {s}", .{std.Io.Dir.path.basename(path)}, 0) catch "Active ULog (long name)");
        // Path and per-stream sample counts stay one hover away.
        if (c.ImGui_BeginItemTooltip()) {
            c.ImGui_TextUnformatted(std.mem.printSentinel(&buffer, "{s}", .{path}, 0) catch "(long path)");
            inline for (types.kinds) |kind| {
                if (@field(session, @tagName(kind))) |stream| {
                    c.ImGui_TextDisabled("%s", (std.mem.printSentinel(&buffer, "{s}: {d} samples", .{ @tagName(kind), stream.samples.len }, 0) catch unreachable).ptr);
                }
            }
            c.ImGui_EndTooltip();
        }
    } else c.ImGui_TextDisabled("No ULog imported");
    if (source.message[0] != 0) c.ImGui_TextWrapped("%s", @as([*:0]const u8, &source.message));
    return open;
}

/// Returns true when the user asks to import the ULog path.
pub fn drawControls(self: *Ui, session: *Session, source: *const LogSource, log_path: *[4096:0]u8) bool {
    _ = self;
    const open = drawLog(session, source, log_path);
    c.ImGui_SeparatorText("Offset");
    const previous = session.offset_seconds;
    _ = c.ImGui_InputDoubleEx("Offset (s)", &session.offset_seconds, 0, 0, "%.3f", 0);
    c.ImGui_SetItemTooltip("Positive offset shows later telemetry. Source changes reset the offset.");
    if (!std.math.isFinite(session.offset_seconds)) session.offset_seconds = previous;
    inline for (.{ .{ "-1 s", -1.0 }, .{ "-0.1 s", -0.1 }, .{ "+0.1 s", 0.1 }, .{ "+1 s", 1.0 } }) |button| {
        if (c.ImGui_Button(button[0])) {
            const next = session.offset_seconds + button[1];
            if (std.math.isFinite(next)) session.offset_seconds = next;
        }
        c.ImGui_SameLine();
    }
    if (c.ImGui_Button("Reset offset")) session.offset_seconds = 0;
    return open;
}

/// Base sizes at 1.0x UI scale; every drawing is multiplied by the scale.
const stick_size: f32 = 100;
const horizon_scale: f32 = 0.5;
const path_height: f32 = 130;

/// The compact instrument window: sticks and horizon in one row, the values
/// in a two-pair grid, then the GPS path and a collapsed flight summary. It
/// sizes itself to its content, so UI scale changes need no manual resize.
pub fn drawOverlay(self: *Ui, session: *const Session, snapshot: types.Snapshot) void {
    _ = self;
    const scale = c.ImGui_GetStyle().*.FontScaleMain;
    c.ImGui_SetNextWindowPos(.{ .x = 570 * scale, .y = 24 * scale }, c.ImGuiCond_FirstUseEver);
    if (c.ImGui_Begin("Instruments", null, c.ImGuiWindowFlags_AlwaysAutoResize)) {
        const spacing = c.ImGui_GetStyle().*.ItemSpacing.x;
        const sticks: ?types.Sticks = if (snapshot.sticks == .available) snapshot.sticks.available else null;
        stick(if (sticks) |v| .{ v.yaw, v.throttle * 2 - 1 } else null, stick_size * scale);
        stickTooltip("Left stick: yaw / throttle (mode 2)", snapshot.sticks);
        c.ImGui_SameLine();
        stick(if (sticks) |v| .{ v.roll, v.pitch } else null, stick_size * scale);
        stickTooltip("Right stick: roll / pitch", snapshot.sticks);
        c.ImGui_SameLine();
        attitudeIndicator(snapshot.attitude, horizon_scale * scale);
        const width = 2 * stick_size * scale + horizon.width * horizon_scale * scale + 2 * spacing;

        drawValues(snapshot);
        if (session.position != null and c.ImGui_CollapsingHeader("Flight path", c.ImGuiTreeNodeFlags_DefaultOpen)) {
            flightPath(session, snapshot.position, width, path_height * scale);
        }
        if (c.ImGui_CollapsingHeader("Flight summary", 0)) flightSummary(session);
    }
    c.ImGui_End();
}

/// Current values, two label/value pairs per row. Kinds absent from the log
/// are hidden; any other missing value shows "--" with the reason on hover.
fn drawValues(snapshot: types.Snapshot) void {
    if (!c.ImGui_BeginTable("values", 4, c.ImGuiTableFlags_SizingFixedFit)) return;
    defer c.ImGui_EndTable();
    var buffer: [128]u8 = undefined;
    switch (snapshot.airspeed) {
        .available => |v| cell("IAS", fmtZ(&buffer, "{d:.1} m/s", .{v})),
        .unavailable => |reason| missing("IAS", reason),
    }
    switch (snapshot.ground_speed) {
        .available => |v| cell("GS", fmtZ(&buffer, "{d:.1} m/s", .{v})),
        .unavailable => |reason| missing("GS", reason),
    }
    switch (snapshot.altitude) {
        .available => |v| if (v.relative_m) |rel|
            cell("Alt", fmtZ(&buffer, "{d:.1} m (AMSL {d:.1} m)", .{ rel, v.amsl_m }))
        else
            cell("Alt", fmtZ(&buffer, "{d:.1} m AMSL", .{v.amsl_m})),
        .unavailable => |reason| missing("Alt", reason),
    }
    switch (snapshot.flight_mode) {
        .available => |v| cell("Mode", fmtZ(&buffer, "{s}, {s}", .{ types.flightModeName(v.nav_state), types.armingStateName(v.arming_state) })),
        .unavailable => |reason| missing("Mode", reason),
    }
    switch (snapshot.battery) {
        .available => |v| cell("Bat", fmtZ(&buffer, "{d:.1} V {d:.1} A {d:.0}%", .{ v.voltage_v, v.current_a, v.remaining * 100 })),
        .unavailable => |reason| missing("Bat", reason),
    }
    switch (snapshot.attitude) {
        .available => |v| {
            const deg: f32 = 180.0 / std.math.pi;
            cell("Att", fmtZ(&buffer, "R {d:.0} P {d:.0} Y {d:.0}", .{ v.roll * deg, v.pitch * deg, v.yaw * deg }));
        },
        .unavailable => |reason| missing("Att", reason),
    }
}

fn fmtZ(buffer: []u8, comptime format: []const u8, args: anytype) [*:0]const u8 {
    const text: [:0]const u8 = std.mem.printSentinel(buffer, format, args, 0) catch "...";
    return text.ptr;
}

fn cell(label: [*:0]const u8, text: [*:0]const u8) void {
    _ = c.ImGui_TableNextColumn();
    c.ImGui_TextDisabled("%s", label);
    _ = c.ImGui_TableNextColumn();
    c.ImGui_TextUnformatted(text);
}

fn missing(label: [*:0]const u8, reason: types.Reason) void {
    if (reason == .not_loaded) return;
    cell(label, "--");
    c.ImGui_SetItemTooltip("%s", reasonText(reason).ptr);
}

fn reasonText(reason: types.Reason) [:0]const u8 {
    return switch (reason) {
        .not_loaded => "Not in the log",
        .no_video_position => "No video position",
        .outside_range => "Outside the log's time range",
        .invalid_sample => "Invalid sample",
        .stale_sample => "Stale sample (older than 500 ms)",
    };
}

fn stickTooltip(name: [*:0]const u8, result: types.Result(types.Sticks)) void {
    switch (result) {
        .available => c.ImGui_SetItemTooltip("%s", name),
        .unavailable => |reason| c.ImGui_SetItemTooltip("%s\n%s", name, reasonText(reason).ptr),
    }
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
    const v = summary.calculate(&sources);
    if (!c.ImGui_BeginTable("summary", 2, c.ImGuiTableFlags_SizingFixedFit)) return;
    defer c.ImGui_EndTable();
    var buffer: [128]u8 = undefined;
    if (v.duration_s) |d| cell("Duration", fmtZ(&buffer, "{d:.1} s", .{d}));
    if (v.distance_m) |d| cell("GPS distance", fmtZ(&buffer, "{d:.0} m", .{d}));
    if (v.height_max_m) |h| cell("Max height", fmtZ(&buffer, "{d:.1} m", .{h}));
    if (v.altitude_min_m != null) cell("Altitude", fmtZ(&buffer, "{d:.1} .. {d:.1} m AMSL", .{ v.altitude_min_m.?, v.altitude_max_m.? }));
    if (v.peak_ground_speed_m_s) |d| cell("Peak GS", fmtZ(&buffer, "{d:.1} m/s", .{d}));
    if (v.peak_airspeed_m_s) |d| cell("Peak IAS", fmtZ(&buffer, "{d:.1} m/s", .{d}));
    if (v.battery_min_remaining != null) cell("Battery", fmtZ(&buffer, "{d:.0}% .. {d:.0}%", .{ v.battery_min_remaining.? * 100, v.battery_max_remaining.? * 100 }));
}

fn centeredText(draw: *c.ImDrawList, p: c.ImVec2, end: c.ImVec2, text: [*:0]const u8) void {
    const size = c.ImGui_CalcTextSize(text);
    c.ImDrawList_AddText(draw, .{ .x = (p.x + end.x - size.x) / 2, .y = (p.y + end.y - size.y) / 2 }, 0xffffffff, text);
}

fn flightPath(session: *const Session, current: types.Result(types.Position), width: f32, height: f32) void {
    const p = c.ImGui_GetCursorScreenPos();
    const end: c.ImVec2 = .{ .x = p.x + width, .y = p.y + height };
    const draw = c.ImGui_GetWindowDrawList();
    c.ImDrawList_AddRectFilled(draw, p, end, 0xff20252a);
    defer c.ImGui_Dummy(.{ .x = width, .y = height });
    const stream = session.position.?;
    const b = path_view.bounds(stream.samples) orelse {
        centeredText(draw, p, end, "No valid GPS samples");
        return;
    };
    var previous: ?c.ImVec2 = null;
    for (stream.samples) |sample| {
        if (!sample.valid) {
            previous = null;
            continue;
        }
        const q = path_view.project(sample.value, b, width, height, 8);
        const point: c.ImVec2 = .{ .x = p.x + q.x, .y = p.y + q.y };
        if (previous) |old| c.ImDrawList_AddLine(draw, old, point, 0xff55b9ff);
        previous = point;
    }
    if (current == .available) {
        const q = path_view.project(current.available, b, width, height, 8);
        c.ImDrawList_AddCircleFilled(draw, .{ .x = p.x + q.x, .y = p.y + q.y }, 4, 0xff40eaff, 16);
    }
    c.ImDrawList_AddRect(draw, p, end, 0xff999999);
}

/// Horizon geometry is in unscaled instrument pixels; `k` maps it to screen.
fn screen(center: c.ImVec2, point: horizon.Point, k: f32) c.ImVec2 {
    return .{ .x = center.x + point.x * k, .y = center.y + point.y * k };
}

fn attitudeIndicator(result: types.Result(types.Attitude), k: f32) void {
    const p = c.ImGui_GetCursorScreenPos();
    const draw = c.ImGui_GetWindowDrawList();
    const size: c.ImVec2 = .{ .x = horizon.width * k, .y = horizon.height * k };
    const end: c.ImVec2 = .{ .x = p.x + size.x, .y = p.y + size.y };
    const center: c.ImVec2 = .{ .x = p.x + size.x / 2, .y = p.y + size.y / 2 };
    c.ImDrawList_PushClipRect(draw, p, end, true);
    if (result == .available) {
        const v = result.available;
        c.ImDrawList_AddRectFilled(draw, p, end, 0xffb87932);
        const ground = horizon.ground(v.roll, v.pitch);
        var points: [8]c.ImVec2 = undefined;
        for (ground.points[0..ground.len], 0..) |point, i| points[i] = screen(center, point, k);
        if (ground.len >= 3) c.ImDrawList_AddConvexPolyFilled(draw, &points, @intCast(ground.len), 0xff365f8b, 0);
        // Long horizon line is scissored to the instrument rectangle.
        c.ImDrawList_AddLine(draw, screen(center, horizon.transform(.{ .x = -400, .y = 0 }, v.roll, v.pitch), k), screen(center, horizon.transform(.{ .x = 400, .y = 0 }, v.roll, v.pitch), k), 0xffffffff);
        var degrees: i32 = -80;
        while (degrees <= 80) : (degrees += 10) {
            if (degrees == 0) continue;
            const y = -@as(f32, @floatFromInt(degrees)) * horizon.pixels_per_degree;
            const major = @mod(degrees, 20) == 0;
            const half: f32 = if (major) 32 else 20;
            c.ImDrawList_AddLine(draw, screen(center, horizon.transform(.{ .x = -half, .y = y }, v.roll, v.pitch), k), screen(center, horizon.transform(.{ .x = half, .y = y }, v.roll, v.pitch), k), 0xffeeeeee);
            // Only the 20-degree marks are labelled: at the compact size the
            // 10-degree labels would overlap.
            if (!major) continue;
            var label: [16]u8 = undefined;
            const text = std.mem.printSentinel(&label, "{d}", .{degrees}, 0) catch unreachable;
            c.ImDrawList_AddText(draw, screen(center, horizon.transform(.{ .x = half + 6, .y = y - 10 }, v.roll, v.pitch), k), 0xffffffff, text);
        }
        // Fixed bank scale; pointer rotates with the horizon.
        for ([_]f32{ -60, -45, -30, -20, -10, 0, 10, 20, 30, 45, 60 }) |degrees_bank| {
            const angle = degrees_bank * (std.math.pi / 180.0);
            const inner: f32 = if (@mod(@as(i32, @intFromFloat(degrees_bank)), 30) == 0) 72 else 78;
            c.ImDrawList_AddLine(draw, screen(center, .{ .x = @sin(angle) * inner, .y = -@cos(angle) * inner }, k), screen(center, .{ .x = @sin(angle) * 87, .y = -@cos(angle) * 87 }, k), 0xffffffff);
        }
        const pointer = [_]c.ImVec2{
            screen(center, horizon.transform(.{ .x = 0, .y = -70 }, v.roll, 0), k),
            screen(center, horizon.transform(.{ .x = 7, .y = -59 }, v.roll, 0), k),
            screen(center, horizon.transform(.{ .x = -7, .y = -59 }, v.roll, 0), k),
        };
        c.ImDrawList_AddConvexPolyFilled(draw, &pointer, pointer.len, 0xff40eaff, 0);
        // Aircraft stays fixed: wings and center reference, independent of yaw.
        c.ImDrawList_AddRectFilled(draw, screen(center, .{ .x = -55, .y = -3 }, k), screen(center, .{ .x = -15, .y = 3 }, k), 0xff40eaff);
        c.ImDrawList_AddRectFilled(draw, screen(center, .{ .x = 15, .y = -3 }, k), screen(center, .{ .x = 55, .y = 3 }, k), 0xff40eaff);
        c.ImDrawList_AddCircle(draw, center, 6 * k, 0xff40eaff);
        c.ImDrawList_AddCircleFilled(draw, center, 2, 0xff40eaff, 12);
    } else {
        c.ImDrawList_AddRectFilled(draw, p, end, 0xff252525);
        centeredText(draw, p, end, "NO ATTITUDE");
    }
    c.ImDrawList_PopClipRect(draw);
    c.ImDrawList_AddRect(draw, p, end, 0xff999999);
    c.ImGui_Dummy(size);
    if (result == .unavailable) c.ImGui_SetItemTooltip("Attitude: %s", reasonText(result.unavailable).ptr);
}

/// A square stick box of `size` pixels; null draws the empty box.
fn stick(position: ?[2]f32, size: f32) void {
    const p = c.ImGui_GetCursorScreenPos();
    const draw = c.ImGui_GetWindowDrawList();
    const half = size / 2;
    const center: c.ImVec2 = .{ .x = p.x + half, .y = p.y + half };
    c.ImDrawList_AddRectFilled(draw, p, .{ .x = p.x + size, .y = p.y + size }, 0xff20252a);
    c.ImDrawList_AddLine(draw, .{ .x = center.x, .y = p.y }, .{ .x = center.x, .y = p.y + size }, 0xff555555);
    c.ImDrawList_AddLine(draw, .{ .x = p.x, .y = center.y }, .{ .x = p.x + size, .y = center.y }, 0xff555555);
    c.ImDrawList_AddRect(draw, p, .{ .x = p.x + size, .y = p.y + size }, 0xff999999);
    if (position) |v| {
        const reach = half - 6;
        c.ImDrawList_AddCircleFilled(draw, .{ .x = center.x + std.math.clamp(v[0], -1, 1) * reach, .y = center.y - std.math.clamp(v[1], -1, 1) * reach }, 5, 0xff70df70, 20);
    }
    c.ImGui_Dummy(.{ .x = size, .y = size });
}
