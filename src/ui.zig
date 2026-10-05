const std = @import("std");
const c = @import("c.zig").bindings;
const Ui = @This();
const Player = @import("player.zig");
const playback = @import("playback.zig");
const TelemetrySession = @import("telemetry/session.zig");
const TelemetryUi = @import("telemetry/ui.zig");
const Folder = @import("folder.zig");
const PlotWidget = @import("telemetry/plot_ui.zig");
const plot = @import("telemetry/plot.zig");

path: [4096:0]u8 = @splat(0),
seek_preview: f32 = 0,
dragging: bool = false,
telemetry: TelemetryUi = .{},
vibration_plot: PlotWidget = .{},
show_graphs: bool = true,

pub fn setPath(self: *Ui, path: []const u8) void {
    const len = @min(path.len, self.path.len - 1);
    @memcpy(self.path[0..len], path[0..len]);
    self.path[len] = 0;
}

/// Returns true when the user requests application shutdown.
pub fn draw(self: *Ui, player: *Player, telemetry: *TelemetrySession, io_handle: std.Io, folder: *Folder) bool {
    var quit = false;
    c.ImGui_SetNextWindowPos(.{ .x = 24, .y = 24 }, c.ImGuiCond_FirstUseEver);
    c.ImGui_SetNextWindowSize(.{ .x = 520, .y = 590 }, c.ImGuiCond_FirstUseEver);
    if (c.ImGui_Begin("Ulog Syncer", null, 0)) {
        if (folder.path) |path| {
            c.ImGui_TextUnformatted(path);
            if (drawFileArrows("Videos", "##videos", &folder.videos, player.loading)) |video| {
                self.setPath(video);
                self.dragging = false;
                player.load(video);
            }
            if (drawFileArrows("ULogs", "##logs", &folder.logs, false)) |log| {
                self.telemetry.setLogPath(log);
                if (self.telemetry.log_source.inspect(io_handle, telemetry.allocator, log)) {
                    _ = self.telemetry.log_source.importSelected(io_handle, telemetry);
                }
            }
            c.ImGui_Separator();
        }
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

        var speed_buffer: [32]u8 = undefined;
        const speed_label = std.fmt.bufPrintZ(&speed_buffer, "{d:.2}x", .{player.speed}) catch unreachable;
        if (c.ImGui_BeginCombo("Playback speed", speed_label, 0)) {
            for (playback.speed_steps) |speed| {
                var label_buffer: [32]u8 = undefined;
                const label = std.fmt.bufPrintZ(&label_buffer, "{d:.2}x", .{speed}) catch unreachable;
                if (c.ImGui_SelectableEx(label, player.speed == speed, 0, .{ .x = 0, .y = 0 })) player.setSpeed(speed);
            }
            c.ImGui_EndCombo();
        }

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
        _ = c.ImGui_Checkbox("Show graphs", &self.show_graphs);
        c.ImGui_Separator();
        quit = c.ImGui_Button("Quit");
    }
    c.ImGui_End();
    TelemetryUi.drawOverlay(telemetry, telemetry.snapshot(player.position));
    if (self.show_graphs) self.drawGraphs(player, telemetry);
    return quit;
}

fn drawGraphs(self: *Ui, player: *Player, telemetry: *const TelemetrySession) void {
    const display = c.ImGui_GetIO().*.DisplaySize;
    const height = @min(260, display.y * 0.4);
    c.ImGui_SetNextWindowPos(.{ .x = 0, .y = display.y - height }, c.ImGuiCond_Always);
    c.ImGui_SetNextWindowSize(.{ .x = display.x, .y = height }, c.ImGuiCond_Always);
    if (c.ImGui_Begin("Telemetry graphs", null, c.ImGuiWindowFlags_NoMove | c.ImGuiWindowFlags_NoResize | c.ImGuiWindowFlags_NoCollapse)) {
        if (telemetry.vibration) |stream| {
            const cursor = if (player.position) |p| p + telemetry.offset_seconds else null;
            const seek = self.vibration_plot.draw(f32, stream, plot.scalar, telemetry.revision, telemetry.origin_us, cursor, .{
                .label = "Accel vibration [m/s^2] - selected IMU | time relative to telemetry origin",
                .minimum_y_max = 12,
                .bands = &.{
                    .{ .upper = 4.905, .color = 0xff283d28 },
                    .{ .upper = 9.81, .color = 0xff25435b },
                    .{ .upper = std.math.inf(f32), .color = 0xff29294d },
                },
            });
            if (seek) |t| {
                // Inverse of telemetry target = video position + offset.
                const video_time = t - telemetry.offset_seconds;
                if (player.loaded and player.seekable and player.duration != null and video_time >= 0 and video_time <= player.duration.?) player.seekAbsolute(video_time);
            }
        } else {
            c.ImGui_TextUnformatted("Vibration unavailable: import vehicle_imu_status with float accel_vibration_metric.");
            c.ImGui_TextUnformatted("Instance 0 is selected by default; choose another IMU in the ULog stream selection.");
        }
    }
    c.ImGui_End();
}

/// Cursor labels describe the selected folder entry; active paths are shown
/// separately below, including when an import fails or a manual path is used.
fn drawFileArrows(label: [*:0]const u8, id: [*:0]const u8, files: *Folder.Files, busy: bool) ?[:0]const u8 {
    c.ImGui_PushID(id);
    defer c.ImGui_PopID();
    c.ImGui_TextUnformatted(label);
    c.ImGui_SameLine();
    c.ImGui_BeginDisabled(busy or files.paths.items.len < 2);
    var selected: ?[:0]const u8 = null;
    if (c.ImGui_ArrowButton("previous", c.ImGuiDir_Left)) selected = files.step(false);
    c.ImGui_SameLine();
    if (c.ImGui_ArrowButton("next", c.ImGuiDir_Right)) selected = files.step(true);
    c.ImGui_EndDisabled();
    c.ImGui_SameLine();
    var buffer: [512]u8 = undefined;
    c.ImGui_TextUnformatted(if (files.current()) |path|
        std.fmt.bufPrintZ(&buffer, "{d}/{d}: {s}", .{ files.index + 1, files.paths.items.len, std.fs.path.basename(path) }) catch "Selected file (long name)"
    else
        "No matching files");
    return selected;
}
