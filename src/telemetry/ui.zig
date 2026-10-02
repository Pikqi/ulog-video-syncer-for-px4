const std = @import("std");
const c = @import("../c.zig").bindings;
const Session = @import("session.zig");
const types = @import("types.zig");
const importer = @import("import.zig");
const Ui = @This();

stick_path: [4096:0]u8 = @splat(0),
airspeed_path: [4096:0]u8 = @splat(0),

pub fn setPath(self: *Ui, comptime sticks: bool, path: []const u8) void {
    const buffer = if (sticks) &self.stick_path else &self.airspeed_path;
    const len = @min(path.len, buffer.len - 1);
    @memcpy(buffer[0..len], path[0..len]);
    buffer[len] = 0;
}

pub fn drawControls(self: *Ui, session: *Session, io: std.Io) void {
    c.ImGui_Separator();
    c.ImGui_TextUnformatted("Telemetry CSVs (export both from the same log)");
    _ = c.ImGui_InputText("Sticks CSV", &self.stick_path, self.stick_path.len, 0);
    if (c.ImGui_Button("Load sticks")) _ = importer.load(session, .sticks, .px4_csv, io, std.mem.sliceTo(&self.stick_path, 0));
    c.ImGui_SameLine();
    if (c.ImGui_Button("Unload sticks")) session.unload(.sticks);
    if (session.sticks) |stream| summary(types.Sticks, stream, session.origin_us);
    _ = c.ImGui_InputText("Airspeed CSV", &self.airspeed_path, self.airspeed_path.len, 0);
    if (c.ImGui_Button("Load airspeed")) _ = importer.load(session, .airspeed, .px4_csv, io, std.mem.sliceTo(&self.airspeed_path, 0));
    c.ImGui_SameLine();
    if (c.ImGui_Button("Unload airspeed")) session.unload(.airspeed);
    if (session.airspeed) |stream| summary(f32, stream, session.origin_us);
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
    c.ImGui_SetNextWindowSize(.{ .x = 340, .y = 250 }, c.ImGuiCond_FirstUseEver);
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
    }
    c.ImGui_End();
}

fn missing(label: []const u8, reason: types.Reason) void {
    var buffer: [128]u8 = undefined;
    c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "{s}: No telemetry ({s})", .{ label, @tagName(reason) }) catch unreachable);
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
