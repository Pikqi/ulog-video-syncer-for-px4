const std = @import("std");
const c = @import("c.zig").bindings;
const Ui = @This();
const Player = @import("player.zig");
const playback = @import("playback.zig");
const TelemetrySession = @import("telemetry/session.zig");
const types = @import("telemetry/types.zig");
const TelemetryUi = @import("telemetry/ui.zig");
const Folder = @import("folder.zig");
const GraphUi = @import("telemetry/graphs_ui.zig");
const Shortcuts = @import("shortcuts.zig");
const Workspace = @import("workspace.zig");
const ExportJob = @import("export_job.zig");

/// The editable video path field; `Workspace.video_path` is the loaded video.
path: Workspace.PathBuffer = @splat(0),
/// Set by the Ctrl+S shortcut; the rename runs at the start of the next draw.
save_name_requested: bool = false,
/// A video export running as a child process (Export tab button).
export_job: ExportJob = .{},
seek_preview: f32 = 0,
dragging: bool = false,
telemetry: TelemetryUi = .{},
graphs: GraphUi = .{},
show_graphs: bool = true,
/// F: the graphs panel fills the whole window instead of the bottom 45%.
graphs_fullscreen: bool = false,
/// One-shot: raise the graphs panel above the other windows on the frame
/// fullscreen is entered, so it is not left behind the floating windows.
focus_graphs: bool = false,
/// Shortcut help window, toggled with Shift+/ (?).
show_help: bool = false,
/// Video-less browsing: telemetry position in seconds past the session origin,
/// acting as the position source whenever no video is loaded.
review_position: f64 = 0,
review_duration: f64 = 0,
review_revision: u64 = 0,
/// Whole-UI scale: fonts, style metrics and floating window sizes. Steps of
/// scale_step within scale_min..scale_max; 1 means the ImGui default.
ui_scale: f32 = 1,
applied_scale: f32 = 0,
/// One-shot size ratio for the floating windows, set when the scale changes.
window_scale_ratio: f32 = 1,
main_window_size: c.ImVec2 = .{ .x = 0, .y = 0 },
/// Pristine style snapshot; ScaleAllSizes is relative and lossy, so every
/// scale change rebuilds the live style from this copy.
default_style: c.ImGuiStyle = undefined,

pub const scale_min: f32 = 0.5;
pub const scale_max: f32 = 3.0;
pub const scale_step: f32 = 0.25;

pub fn setPath(self: *Ui, path: []const u8) void {
    Workspace.storePath(&self.path, path);
}

/// Every video load from the UI: the workspace records it and applies its
/// filename sync, then mpv loads it and the path field follows.
pub fn openVideo(self: *Ui, player: *Player, workspace: *Workspace, path: []const u8) void {
    if (!workspace.openVideo(path)) return;
    const video = workspace.videoPath().?;
    self.setPath(video);
    self.dragging = false;
    player.load(video);
}

/// Shortcut handler: the rename needs the player and workspace, so it runs at
/// the start of the next draw.
pub fn requestSaveSyncName(self: *Ui) void {
    self.save_name_requested = true;
}

fn saveSyncName(self: *Ui, player: *const Player, workspace: *Workspace) void {
    if (workspace.saveSyncName(player.loaded)) self.setPath(workspace.videoPath().?);
}

fn drawSyncName(self: *Ui, player: *const Player, workspace: *Workspace) void {
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const result = workspace.syncName(player.loaded, &buffer);
    c.ImGui_BeginDisabled(result != .name);
    if (c.ImGui_Button("Save offset to file name (Ctrl+S)")) self.saveSyncName(player, workspace);
    c.ImGui_EndDisabled();
    var line: [std.Io.Dir.max_path_bytes + 32]u8 = undefined;
    const text: [:0]const u8 = switch (result) {
        .name => |name| std.mem.printSentinel(&line, "Rename to: {s}", .{name}, 0) catch "New name (long)",
        .unavailable => |reason| std.mem.printSentinel(&line, "{s}", .{reason}, 0) catch "Unavailable",
    };
    c.ImGui_SetItemTooltip("%s", text.ptr);
}

const color_error: c.ImVec4 = .{ .x = 1, .y = 0.45, .z = 0.4, .w = 1 };
const color_ok: c.ImVec4 = .{ .x = 0.45, .y = 0.9, .z = 0.45, .w = 1 };
const color_warn: c.ImVec4 = .{ .x = 1, .y = 0.8, .z = 0.35, .w = 1 };

/// Formats for an ImGui "%s" argument; a too long text becomes "...".
fn fmtZ(buffer: []u8, comptime format: []const u8, args: anytype) [*:0]const u8 {
    const text: [:0]const u8 = std.mem.printSentinel(buffer, format, args, 0) catch "...";
    return text.ptr;
}

fn wrappedColored(color: c.ImVec4, text: []const u8) void {
    var buffer: [8192]u8 = undefined;
    c.ImGui_PushTextWrapPos(0);
    c.ImGui_TextColored(color, "%s", fmtZ(&buffer, "{s}", .{text}));
    c.ImGui_PopTextWrapPos();
}

/// Why the export button is disabled, or null when it can start.
fn exportUnavailable(self: *const Ui, player: *const Player, workspace: *const Workspace) ?[:0]const u8 {
    if (!player.loaded or workspace.videoPath() == null) return "Load a video to export it with the HUD";
    if (workspace.log_source.active_path == null) return "Import a ULog to export the video with its HUD";
    if (self.export_job.running()) return "An export is already running";
    return null;
}

/// The export button, its target and the job's state: progress and Cancel
/// while running; the outcome, the child's error lines and the last stderr
/// lines (Export log) until the next start or Dismiss.
fn drawExport(self: *Ui, player: *const Player, workspace: *Workspace) void {
    c.ImGui_PushID("export");
    defer c.ImGui_PopID();
    const job = &self.export_job;
    const unavailable = self.exportUnavailable(player, workspace);
    var line: [std.Io.Dir.max_path_bytes + 64]u8 = undefined;
    // What the button exports; full paths on hover.
    if (c.ImGui_BeginTable("inputs", 2, c.ImGuiTableFlags_SizingFixedFit)) {
        exportRow("Video", workspace.videoPath(), &line);
        exportRow("ULog", workspace.log_source.active_path, &line);
        _ = c.ImGui_TableNextColumn();
        c.ImGui_TextDisabled("Offset");
        _ = c.ImGui_TableNextColumn();
        c.ImGui_TextUnformatted(fmtZ(&line, "{d:.3} s", .{workspace.session.offset_seconds}));
        _ = c.ImGui_TableNextColumn();
        c.ImGui_TextDisabled("Output");
        _ = c.ImGui_TableNextColumn();
        var target: [std.Io.Dir.max_path_bytes]u8 = undefined;
        if (job.running()) {
            pathCell(job.outputSlice(), &line);
        } else if (unavailable != null) {
            c.ImGui_TextDisabled("--");
        } else if (ExportJob.outputPath(&target, workspace.videoPath().?, workspace.log_source.active_path.?, ExportJob.FileSystem{ .io = workspace.io })) |path| {
            // Recomputed every frame (a few stats): the folder may change, and
            // start() picks the name again right before spawning.
            pathCell(path, &line);
        } else |err| c.ImGui_TextColored(color_error, switch (err) {
            error.NoFreeName => "No free output name (-2 .. -999 all exist)",
            error.InvalidUlogName => "The ULog name gives no output name",
            error.NameTooLong => "The output path would be too long",
        });
        c.ImGui_EndTable();
    }
    c.ImGui_BeginDisabled(unavailable != null);
    if (c.ImGui_Button("Export video with HUD")) {
        _ = job.start(workspace.io, .{
            .video = workspace.videoPath().?,
            .ulog = workspace.log_source.active_path.?,
            .offset_seconds = workspace.session.offset_seconds,
        });
    }
    c.ImGui_EndDisabled();
    if (unavailable) |reason| {
        c.ImGui_SameLine();
        c.ImGui_TextDisabled("%s", reason.ptr);
    }

    switch (job.state) {
        .idle => {},
        .running => {
            if (job.progress) |progress| {
                const fraction: f32 = if (progress.expected == 0) 0 else @floatCast(@min(0.99, @as(f64, @floatFromInt(progress.frames)) / @as(f64, @floatFromInt(progress.expected))));
                c.ImGui_ProgressBar(fraction, .{ .x = -std.math.floatMin(f32), .y = 0 }, fmtZ(&line, "{d}/{d} frames ({d}%)", .{ progress.frames, progress.expected, progress.percent }));
                c.ImGui_SetItemTooltip("%s", fmtZ(&line, "{s}", .{job.progressText()}));
            } else {
                c.ImGui_ProgressBar(0, .{ .x = -std.math.floatMin(f32), .y = 0 }, "Starting...");
            }
            if (c.ImGui_Button(if (job.cancel_requested) "Cancelling..." else "Cancel export")) job.cancel();
        },
        .succeeded => wrappedColored(color_ok, job.summaryText()),
        .cancelled => wrappedColored(color_warn, job.summaryText()),
        .failed => {
            wrappedColored(color_error, job.summaryText());
            if (job.errorText().len > 0) wrappedColored(color_error, job.errorText());
        },
    }
    if (job.state != .idle and job.tail_count > 0) {
        if (c.ImGui_CollapsingHeader("Export log", 0)) {
            for (0..job.tail_count) |i| {
                c.ImGui_TextWrapped("%s", fmtZ(&line, "{s}", .{job.tailLine(i)}));
            }
        }
    }
    if (job.state != .idle and job.state != .running) {
        if (c.ImGui_Button("Dismiss")) job.dismiss();
    }
}

fn exportRow(label: [*:0]const u8, path: ?[]const u8, buffer: []u8) void {
    _ = c.ImGui_TableNextColumn();
    c.ImGui_TextDisabled("%s", label);
    _ = c.ImGui_TableNextColumn();
    if (path) |p| pathCell(p, buffer) else c.ImGui_TextDisabled("--");
}

/// A file name with its full path in the tooltip.
fn pathCell(path: []const u8, buffer: []u8) void {
    c.ImGui_TextUnformatted(fmtZ(buffer, "{s}", .{std.Io.Dir.path.basename(path)}));
    c.ImGui_SetItemTooltip("%s", fmtZ(buffer, "{s}", .{path}));
}

/// A one-line export status below the tabs, so a running or failed export
/// is visible from every tab.
fn drawExportStatus(self: *const Ui) void {
    const job = &self.export_job;
    var line: [96]u8 = undefined;
    switch (job.state) {
        .idle => {},
        .running => c.ImGui_TextDisabled("%s", if (job.progress) |p| fmtZ(&line, "Exporting: {d}% (Export tab)", .{p.percent}) else "Exporting: starting (Export tab)"),
        .succeeded => c.ImGui_TextColored(color_ok, "Export finished (Export tab)"),
        .cancelled => c.ImGui_TextColored(color_warn, "Export cancelled (Export tab)"),
        .failed => c.ImGui_TextColored(color_error, "Export failed: see the Export tab"),
    }
}

fn drawNameMessage(workspace: *const Workspace) void {
    if (workspace.message[0] != 0) c.ImGui_TextWrapped("%s", @as([*:0]const u8, &workspace.message));
}
pub fn toggleGraphs(self: *Ui) void {
    self.show_graphs = !self.show_graphs;
}

/// Toggles the fullscreen graphs panel; entering fullscreen also shows the
/// panel if it was hidden.
pub fn toggleGraphsFullscreen(self: *Ui) void {
    self.graphs_fullscreen = !self.graphs_fullscreen;
    if (self.graphs_fullscreen) {
        self.show_graphs = true;
        self.focus_graphs = true;
    }
}

pub fn toggleHelp(self: *Ui) void {
    self.show_help = !self.show_help;
}

pub fn scaleUp(self: *Ui) void {
    self.setScale(self.ui_scale + scale_step);
}

pub fn scaleDown(self: *Ui) void {
    self.setScale(self.ui_scale - scale_step);
}

pub fn resetScale(self: *Ui) void {
    self.setScale(1);
}

fn setScale(self: *Ui, scale: f32) void {
    if (!std.math.isFinite(scale)) return;
    self.ui_scale = std.math.clamp(scale, scale_min, scale_max);
}

/// Captures the startup style as the pristine base for scaling, after any
/// one-time style setup. Call once after ImGui style initialization.
pub fn initStyle(self: *Ui) void {
    const style = c.ImGui_GetStyle();
    style.*.WindowRounding = 4;
    style.*.ChildRounding = 3;
    style.*.FrameRounding = 3;
    style.*.GrabRounding = 2;
    style.*.PopupRounding = 3;
    // ImGui 1.93's dark theme made window backgrounds opaque; keep the
    // video visible through them as with the earlier theme (alpha 0.94).
    style.*.Colors[c.ImGuiCol_WindowBg].w = 0.94;
    self.default_style = style.*;
}

/// Applies ui_scale before each NewFrame: fonts through FontScaleMain, style
/// metrics from the pristine copy through ScaleAllSizes. A mid-session change
/// also flags the floating windows to grow or shrink by the change ratio.
pub fn applyScale(self: *Ui) void {
    if (self.applied_scale == self.ui_scale) return;
    if (self.applied_scale != 0) self.window_scale_ratio = self.ui_scale / self.applied_scale;
    const style = c.ImGui_GetStyle();
    style.* = self.default_style;
    c.ImGuiStyle_ScaleAllSizes(style, self.ui_scale);
    // ScaleAllSizes truncates to whole pixels, so one-pixel borders and the
    // separator thickness become zero below 1.0x. ImGui::SeparatorEx asserts
    // on a nonpositive thickness; keep every border that exists in the
    // pristine style at least one pixel instead of vanishing.
    inline for (.{ "WindowBorderSize", "ChildBorderSize", "PopupBorderSize", "FrameBorderSize", "ImageBorderSize", "TabBorderSize", "TabBarBorderSize", "TabBarOverlineSize", "TreeLinesSize", "DragDropTargetBorderSize", "SeparatorSize", "SeparatorTextBorderSize", "MouseCursorScale" }) |field| {
        @field(style.*, field) = pixelFloor(@field(self.default_style, field), @field(style.*, field));
    }
    style.*.FontScaleMain = self.ui_scale;
    self.applied_scale = self.ui_scale;
}

/// Keeps a scaled size from truncating to zero when the pristine style is at
/// least one pixel; zero-sized defaults stay zero.
fn pixelFloor(pristine: f32, scaled: f32) f32 {
    if (pristine >= 1 and scaled < 1) return 1;
    return scaled;
}

/// Keeps the review timeline in sync with the active telemetry. Source changes
/// reset the position, mirroring the offset reset on source changes.
fn refreshReview(self: *Ui, telemetry: *const TelemetrySession, graphs_end_us: u64) void {
    if (self.review_revision != telemetry.revision) {
        self.review_revision = telemetry.revision;
        self.review_position = 0;
    }
    const end = @max(telemetry.endUs() orelse 0, graphs_end_us);
    self.review_duration = if (end > telemetry.origin_us)
        @as(f64, @floatFromInt(end - telemetry.origin_us)) / 1_000_000
    else
        0;
    self.review_position = std.math.clamp(self.review_position, 0, self.review_duration);
}

/// The position driving telemetry lookup: the video when one is loaded,
/// otherwise the review cursor once telemetry is available.
fn activePosition(self: *const Ui, player: *const Player) ?f64 {
    if (player.loaded) return player.position;
    return if (self.review_duration > 0) self.review_position else null;
}

pub fn seekReview(self: *Ui, seconds: f64) void {
    if (!std.math.isFinite(seconds)) return;
    self.review_position = std.math.clamp(seconds, 0, self.review_duration);
}

pub fn nudgeReview(self: *Ui, delta: f64) void {
    if (!std.math.isFinite(delta)) return;
    self.seekReview(self.review_position + delta);
}

/// Returns true when the user requests application shutdown.
pub fn draw(self: *Ui, player: *Player, workspace: *Workspace) bool {
    var quit = false;
    self.export_job.poll(workspace.io);
    const telemetry = &workspace.session;
    const folder = &workspace.folder;
    if (self.save_name_requested) {
        self.save_name_requested = false;
        self.saveSyncName(player, workspace);
    }
    self.refreshReview(telemetry, workspace.log_source.graphs.end_us);
    const scale = self.ui_scale;
    const display = c.ImGui_GetIO().*.DisplaySize;
    // Default layout: the controls and overlay windows start above the pinned
    // graphs panel, which occupies the bottom 45% of the window.
    const controls_height = @max(240 * scale, display.y * 0.55 - 48);
    if (self.window_scale_ratio != 1) {
        c.ImGui_SetNextWindowSize(.{ .x = self.main_window_size.x * self.window_scale_ratio, .y = self.main_window_size.y * self.window_scale_ratio }, c.ImGuiCond_Always);
    }
    c.ImGui_SetNextWindowPos(.{ .x = 24 * scale, .y = 24 * scale }, c.ImGuiCond_FirstUseEver);
    c.ImGui_SetNextWindowSize(.{ .x = 520 * scale, .y = @min(500 * scale, controls_height) }, c.ImGuiCond_FirstUseEver);
    if (c.ImGui_Begin("Ulog Syncer", null, 0)) {
        self.main_window_size = c.ImGui_GetWindowSize();
        // The folder is shared context for both browsing rows, so it stays
        // visible above the tabs.
        if (folder.path) |path| c.ImGui_TextDisabled("%s", path.ptr);
        if (c.ImGui_BeginTabBar("main", 0)) {
            // Video and telemetry share one tab: loading, position, offset
            // and the file-name sync are one workflow.
            if (c.ImGui_BeginTabItem("Playback", null, 0)) {
                c.ImGui_SeparatorText("Video");
                if (folder.path != null) {
                    if (drawFileArrows("Videos", "##videos", &folder.videos, player.loading)) |video| {
                        self.openVideo(player, workspace, video);
                    }
                }
                _ = c.ImGui_InputText("Video path", &self.path, self.path.len, 0);
                c.ImGui_BeginDisabled(player.loading);
                if (c.ImGui_Button("Open")) self.openVideo(player, workspace, std.mem.sliceTo(&self.path, 0));
                c.ImGui_EndDisabled();
                drawNameMessage(workspace);
                if (player.loaded) {
                    self.drawVideoControls(player);
                } else {
                    // Without a video the transport controls are replaced by the
                    // telemetry review controls instead of staying disabled.
                    self.dragging = false;
                    c.ImGui_TextDisabled(if (player.loading) "Loading video..." else "No video loaded");
                    if (player.errorMessage().len > 0) c.ImGui_TextUnformatted(player.errorMessage());
                    self.drawReviewControls();
                }
                c.ImGui_SeparatorText("Telemetry");
                if (folder.path != null) {
                    if (drawFileArrows("ULogs", "##logs", &folder.logs, false)) |log| _ = workspace.importLog(log);
                }
                if (self.telemetry.drawControls(telemetry, &workspace.log_source, &workspace.log_path)) {
                    _ = workspace.importLog(std.mem.sliceTo(&workspace.log_path, 0));
                }
                self.drawSyncName(player, workspace);
                c.ImGui_EndTabItem();
            }
            if (c.ImGui_BeginTabItem("Export", null, 0)) {
                self.drawExport(player, workspace);
                c.ImGui_EndTabItem();
            }
            if (c.ImGui_BeginTabItem("Display", null, 0)) {
                _ = c.ImGui_Checkbox("Show graphs", &self.show_graphs);
                c.ImGui_SameLine();
                self.drawScaleControls();
                c.ImGui_EndTabItem();
            }
            c.ImGui_EndTabBar();
        }
        c.ImGui_Separator();
        self.drawExportStatus();
        quit = c.ImGui_Button("Quit");
    }
    c.ImGui_End();
    const position = self.activePosition(player);
    self.telemetry.drawOverlay(telemetry, telemetry.snapshot(position));
    self.window_scale_ratio = 1;
    if (self.show_graphs) self.drawGraphs(player, workspace, position);
    self.drawHelp();
    return quit;
}

/// The shortcut list window, generated from the binding table. Auto height,
/// centered horizontally so it stays visible above the graphs panel.
fn drawHelp(self: *Ui) void {
    if (!self.show_help) return;
    const scale = self.ui_scale;
    const display = c.ImGui_GetIO().*.DisplaySize;
    const width = 440 * scale;
    c.ImGui_SetNextWindowPos(.{ .x = (display.x - width) / 2, .y = display.y * 0.2 }, c.ImGuiCond_Appearing);
    c.ImGui_SetNextWindowSize(.{ .x = width, .y = 0 }, c.ImGuiCond_Appearing);
    if (c.ImGui_Begin("Keyboard shortcuts", null, c.ImGuiWindowFlags_NoCollapse)) {
        c.ImGui_TextDisabled("Press ? again to hide. Inactive while typing in a text field.");
        c.ImGui_Separator();
        for (Shortcuts.help_lines) |line| c.ImGui_BulletText("%s", line.ptr);
    }
    c.ImGui_End();
}

fn drawVideoControls(self: *Ui, player: *Player) void {
    if (c.ImGui_Button(if (player.paused or player.eof) "Play" else "Pause")) player.togglePause();
    c.ImGui_BeginDisabled(!player.seekable or player.position == null);
    c.ImGui_SameLine();
    if (c.ImGui_Button("-5 s")) player.seekRelative(-5);
    c.ImGui_SameLine();
    if (c.ImGui_Button("+5 s")) player.seekRelative(5);
    c.ImGui_EndDisabled();
    c.ImGui_SameLine();
    var buffer: [128]u8 = undefined;
    const time = if (player.position != null and player.duration != null)
        std.mem.printSentinel(&buffer, "{d:.2} / {d:.2} s", .{ player.position.?, player.duration.? }, 0) catch unreachable
    else
        "--";
    c.ImGui_TextUnformatted(time);
    if (player.eof or player.seeking) {
        c.ImGui_SameLine();
        c.ImGui_TextDisabled(if (player.eof) "(end)" else "(seeking)");
    }

    var speed_buffer: [32]u8 = undefined;
    const speed_label = std.mem.printSentinel(&speed_buffer, "{d:.2}x", .{player.speed}, 0) catch unreachable;
    if (c.ImGui_BeginCombo("Speed", speed_label, 0)) {
        for (playback.speed_steps) |speed| {
            var label_buffer: [32]u8 = undefined;
            const label = std.mem.printSentinel(&label_buffer, "{d:.2}x", .{speed}, 0) catch unreachable;
            if (c.ImGui_SelectableEx(label, player.speed == speed, 0, .{ .x = 0, .y = 0 })) player.setSpeed(speed);
        }
        c.ImGui_EndCombo();
    }

    const can_seek = player.seekable and player.duration != null and player.duration.? > 0;
    c.ImGui_BeginDisabled(!can_seek);
    if (!self.dragging) self.seek_preview = @floatCast(player.position orelse 0);
    _ = c.ImGui_SliderFloatEx("Position", &self.seek_preview, 0, @floatCast(player.duration orelse 0), "%.2f s", 0);
    if (c.ImGui_IsItemDeactivatedAfterEdit() and can_seek) player.seekAbsolute(self.seek_preview);
    self.dragging = c.ImGui_IsItemActive();
    c.ImGui_EndDisabled();
    if (player.errorMessage().len > 0) c.ImGui_TextUnformatted(player.errorMessage());
}

fn drawScaleControls(self: *Ui) void {
    c.ImGui_PushID("scale");
    defer c.ImGui_PopID();
    var buffer: [48]u8 = undefined;
    c.ImGui_TextUnformatted(std.mem.printSentinel(&buffer, "UI scale {d:.2}x", .{self.ui_scale}, 0) catch unreachable);
    c.ImGui_SameLine();
    if (c.ImGui_Button("-")) self.scaleDown();
    c.ImGui_SameLine();
    if (c.ImGui_Button("+")) self.scaleUp();
    c.ImGui_SameLine();
    if (c.ImGui_Button("Reset")) self.resetScale();
    c.ImGui_TextDisabled("Press ? (Shift+/) to show all shortcuts");
}

fn drawReviewControls(self: *Ui) void {
    if (self.review_duration <= 0) return;
    // Scope IDs: the -5 s/+5 s labels would otherwise collide with the video
    // seek buttons in the same window when a video loads later.
    c.ImGui_PushID("review");
    defer c.ImGui_PopID();
    var preview: f32 = @floatCast(self.review_position);
    _ = c.ImGui_SliderFloatEx("Position", &preview, 0, @floatCast(self.review_duration), "%.2f s", 0);
    c.ImGui_SetItemTooltip("Telemetry position. Arrow keys and graph click/drag also move it.");
    self.seekReview(preview);
    if (c.ImGui_Button("-5 s")) self.nudgeReview(-5);
    c.ImGui_SameLine();
    if (c.ImGui_Button("+5 s")) self.nudgeReview(5);
    c.ImGui_SameLine();
    var buffer: [96]u8 = undefined;
    c.ImGui_TextUnformatted(std.mem.printSentinel(&buffer, "{d:.2} / {d:.2} s", .{ self.review_position, self.review_duration }, 0) catch unreachable);
}

fn drawGraphs(self: *Ui, player: *Player, workspace: *Workspace, position: ?f64) void {
    const telemetry = &workspace.session;
    const display = c.ImGui_GetIO().*.DisplaySize;
    const height = if (self.graphs_fullscreen) display.y else display.y * 0.45;
    // Pinned to the bottom edge: always full width and following the window
    // size, not only on first appearance. Fullscreen covers the whole window.
    // Opaque when fullscreen so the covered windows do not show through.
    if (self.graphs_fullscreen) c.ImGui_SetNextWindowBgAlpha(1);
    if (self.focus_graphs) c.ImGui_SetNextWindowFocus();
    self.focus_graphs = false;
    c.ImGui_SetNextWindowPos(.{ .x = 0, .y = display.y - height }, c.ImGuiCond_Always);
    c.ImGui_SetNextWindowSize(.{ .x = display.x, .y = height }, c.ImGuiCond_Always);
    if (c.ImGui_Begin("Telemetry graphs", null, c.ImGuiWindowFlags_NoCollapse | c.ImGuiWindowFlags_NoResize | c.ImGuiWindowFlags_NoMove)) {
        const source = &workspace.log_source;
        const cursor = if (position) |p| p + telemetry.offset_seconds else null;
        if (self.graphs.render(&source.graphs, telemetry.allocator, source.graph_revision, telemetry.origin_us, cursor, player.loaded)) |t| {
            const target = t - telemetry.offset_seconds;
            if (player.loaded) {
                if (player.seekable and player.duration != null and target >= 0 and target <= player.duration.?) player.seekAbsolute(target);
            } else self.seekReview(target);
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
        std.mem.printSentinel(&buffer, "{d}/{d}: {s}", .{ files.index + 1, files.paths.items.len, std.Io.Dir.path.basename(path) }, 0) catch "Selected file (long name)"
    else
        "No matching files");
    return selected;
}

fn testStream(comptime T: type, allocator: std.mem.Allocator, path: []const u8, samples: []const types.Sample(T)) !types.Stream(T) {
    const owned = try allocator.dupe(types.Sample(T), samples);
    errdefer allocator.free(owned);
    return .{ .samples = owned, .path = try allocator.dupe(u8, path) };
}

test "review cursor tracks telemetry ranges, clamps and resets on source change" {
    const a = std.testing.allocator;
    var ui: Ui = .{};
    var session: TelemetrySession = .{ .allocator = a };
    defer session.deinit();

    ui.refreshReview(&session, 0);
    try std.testing.expectEqual(@as(f64, 0), ui.review_duration);

    try session.replace(.airspeed, try testStream(f32, a, "air", &.{
        .{ .timestamp_us = 1_000_000, .value = 4, .valid = true },
        .{ .timestamp_us = 4_000_000, .value = 5, .valid = true },
    }));
    ui.refreshReview(&session, 0);
    try std.testing.expectEqual(@as(f64, 3), ui.review_duration);

    ui.nudgeReview(10);
    try std.testing.expectEqual(@as(f64, 3), ui.review_position);
    ui.nudgeReview(-10);
    try std.testing.expectEqual(@as(f64, 0), ui.review_position);
    ui.seekReview(std.math.nan(f64));
    try std.testing.expectEqual(@as(f64, 0), ui.review_position);

    // Graph-only series extend the range past the overlay streams.
    ui.refreshReview(&session, 6_000_000);
    try std.testing.expectEqual(@as(f64, 5), ui.review_duration);
    ui.seekReview(4);
    try std.testing.expectEqual(@as(f64, 4), ui.review_position);

    try session.replace(.airspeed, try testStream(f32, a, "air", &.{.{ .timestamp_us = 1_000_000, .value = 4, .valid = true }}));
    ui.refreshReview(&session, 6_000_000);
    try std.testing.expectEqual(@as(f64, 0), ui.review_position);
    try std.testing.expectEqual(@as(f64, 5), ui.review_duration);
}

test "ui scale steps, clamps and resets" {
    var ui: Ui = .{};
    try std.testing.expectEqual(@as(f32, 1), ui.ui_scale);
    ui.scaleUp();
    try std.testing.expectEqual(@as(f32, 1.25), ui.ui_scale);
    ui.scaleDown();
    try std.testing.expectEqual(@as(f32, 1), ui.ui_scale);
    ui.setScale(scale_min - scale_step);
    try std.testing.expectEqual(scale_min, ui.ui_scale);
    ui.setScale(scale_max + scale_step);
    try std.testing.expectEqual(scale_max, ui.ui_scale);
    ui.resetScale();
    try std.testing.expectEqual(@as(f32, 1), ui.ui_scale);
    ui.setScale(std.math.nan(f32));
    try std.testing.expectEqual(@as(f32, 1), ui.ui_scale);
}

test "scaled style sizes keep a one-pixel floor" {
    // One-pixel borders survive scaling down; zero-sized defaults stay zero.
    try std.testing.expectEqual(@as(f32, 1), pixelFloor(1, 0));
    try std.testing.expectEqual(@as(f32, 1), pixelFloor(1, 0.75));
    try std.testing.expectEqual(@as(f32, 2), pixelFloor(4, 2));
    try std.testing.expectEqual(@as(f32, 3), pixelFloor(3, 3));
    try std.testing.expectEqual(@as(f32, 0), pixelFloor(0, 0));
    try std.testing.expectEqual(@as(f32, 0), pixelFloor(0.5, 0));
}

test "video position wins over the review cursor once loaded" {
    var ui: Ui = .{};
    ui.review_duration = 10;
    ui.review_position = 4;
    var player: Player = .{ .handle = undefined, .renderer = undefined };
    try std.testing.expectEqual(@as(?f64, 4), ui.activePosition(&player));
    player.loaded = true;
    player.position = null;
    try std.testing.expect(ui.activePosition(&player) == null);
    player.position = 2;
    try std.testing.expectEqual(@as(?f64, 2), ui.activePosition(&player));
}
