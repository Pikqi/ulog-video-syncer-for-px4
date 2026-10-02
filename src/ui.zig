const std = @import("std");
const c = @import("c.zig").bindings;
const Ui = @This();
const Player = @import("player.zig");
const TelemetrySession = @import("telemetry/session.zig");
const TelemetryUi = @import("telemetry/ui.zig");

path: [4096:0]u8 = @splat(0),
seek_preview: f32 = 0,
dragging: bool = false,
telemetry: TelemetryUi = .{},

pub fn setPath(self: *Ui, path: []const u8) void {
    const len = @min(path.len, self.path.len - 1);
    @memcpy(self.path[0..len], path[0..len]);
    self.path[len] = 0;
}

/// Returns true when the user requests application shutdown.
pub fn draw(self: *Ui, player: *Player, telemetry: *TelemetrySession, io_handle: std.Io) bool {
    var quit = false;
    c.ImGui_SetNextWindowPos(.{ .x = 24, .y = 24 }, c.ImGuiCond_FirstUseEver);
    c.ImGui_SetNextWindowSize(.{ .x = 520, .y = 590 }, c.ImGuiCond_FirstUseEver);
    if (c.ImGui_Begin("Ulog Syncer", null, 0)) {
        _ = c.ImGui_InputText("Video path", &self.path, self.path.len, 0);
        c.ImGui_BeginDisabled(player.loading);
        if (c.ImGui_Button("Open")) player.load(std.mem.sliceTo(&self.path, 0));
        c.ImGui_EndDisabled();
        c.ImGui_Separator();
        c.ImGui_BeginDisabled(!player.loaded);
        if (c.ImGui_Button(if (player.paused or player.eof) "Play" else "Pause")) player.togglePause();
        c.ImGui_EndDisabled();
        c.ImGui_BeginDisabled(!player.loaded or !player.seekable or player.position == null);
        c.ImGui_SameLine();
        if (c.ImGui_Button("-5 s")) player.seekRelative(-5);
        c.ImGui_SameLine();
        if (c.ImGui_Button("+5 s")) player.seekRelative(5);
        c.ImGui_EndDisabled();

        const can_seek = player.loaded and player.seekable and player.duration != null and player.duration.? > 0;
        c.ImGui_BeginDisabled(!can_seek);
        if (!self.dragging) self.seek_preview = @floatCast(player.position orelse 0);
        _ = c.ImGui_SliderFloat("Position", &self.seek_preview, 0, @floatCast(player.duration orelse 0));
        if (c.ImGui_IsItemDeactivatedAfterEdit() and can_seek) player.seekAbsolute(self.seek_preview);
        self.dragging = c.ImGui_IsItemActive();
        c.ImGui_EndDisabled();
        var buffer: [128]u8 = undefined;
        const time = if (player.position != null and player.duration != null)
            std.fmt.bufPrintZ(&buffer, "{d:.2} / {d:.2} s", .{ player.position.?, player.duration.? }) catch unreachable
        else
            "Time unavailable";
        c.ImGui_TextUnformatted(time);
        c.ImGui_TextUnformatted(if (player.loading) "Loading..." else if (!player.loaded) "No video" else if (player.eof) "End of video" else if (player.seeking) "Seeking..." else if (player.paused) "Paused" else "Playing");
        if (player.errorMessage().len > 0) c.ImGui_TextUnformatted(player.errorMessage());
        self.telemetry.drawControls(telemetry, io_handle);
        c.ImGui_Separator();
        quit = c.ImGui_Button("Quit");
    }
    c.ImGui_End();
    TelemetryUi.drawOverlay(telemetry.snapshot(player.position));
    // Respect text entry and keyboard-focused widgets rather than stealing
    // arrows/Space from ImGui navigation.
    const io = c.ImGui_GetIO();
    if (!io.*.WantCaptureKeyboard and !io.*.WantTextInput) {
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_Space)) player.togglePause();
        const step: f64 = if (io.*.KeyShift) 30 else 5;
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_LeftArrow)) player.seekRelative(-step);
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_RightArrow)) player.seekRelative(step);
        if (c.ImGui_IsKeyPressed(c.ImGuiKey_Home)) player.seekAbsolute(0);
    }
    return quit;
}
