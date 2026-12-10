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
const Graphs = @import("telemetry/graphs.zig");
const Shortcuts = @import("shortcuts.zig");
const sync_name = @import("sync_name.zig");

path: [4096:0]u8 = @splat(0),
/// The video handed to mpv (unlike the editable path field), kept in step
/// with sync renames.
video_path: [4096:0]u8 = @splat(0),
/// The --ulog path. While it is the active log, a video filename's ULog never
/// replaces it; the filename's offset applies only when the stems match.
pinned_log: [4096:0]u8 = @splat(0),
/// Set by the Ctrl+S shortcut; the rename runs at the start of the next draw.
save_name_requested: bool = false,
/// Result of the last filename load or sync rename.
name_message: [1024:0]u8 = @splat(0),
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
    storePath(&self.path, path);
}

/// Copies a path into a fixed buffer, truncating; the source may alias it.
fn storePath(buffer: *[4096:0]u8, path: []const u8) void {
    const len = @min(path.len, buffer.len - 1);
    std.mem.copyForwards(u8, buffer[0..len], path[0..len]);
    buffer[len] = 0;
}

pub fn setPinnedLog(self: *Ui, path: []const u8) void {
    storePath(&self.pinned_log, path);
}

fn setNameMessage(self: *Ui, comptime format: []const u8, args: anytype) void {
    _ = std.fmt.bufPrintZ(&self.name_message, format, args) catch {
        const truncated = "(message truncated)";
        @memcpy(self.name_message[0..truncated.len], truncated);
        self.name_message[truncated.len] = 0;
    };
}

/// Every video load goes through here: it records the active path, starts
/// mpv and applies a sync suffix (ULog and offset) found in the file name.
pub fn openVideo(self: *Ui, player: *Player, telemetry: *TelemetrySession, io_handle: std.Io, folder: *Folder, path: []const u8) void {
    if (path.len == 0) return;
    storePath(&self.video_path, path);
    storePath(&self.path, path);
    self.dragging = false;
    const video = std.mem.sliceTo(&self.video_path, 0);
    player.load(video);
    self.applyFilenameSync(telemetry, io_handle, folder, video);
}

/// Imports the ULog named by the video's sync suffix (unless it is already
/// active or --ulog is pinned) and then sets the encoded offset. Any failure
/// keeps the current telemetry and offset and only reports a message.
fn applyFilenameSync(self: *Ui, telemetry: *TelemetrySession, io_handle: std.Io, folder: *Folder, video: []const u8) void {
    self.name_message[0] = 0;
    const parsed = sync_name.parse(video) orelse return;
    const source = &self.telemetry.log_source;
    const active_matches = if (source.active_path) |active| std.mem.eql(u8, sync_name.ulogStem(active), parsed.ulog_stem) else false;
    if (!active_matches) {
        if (self.pinnedLogActive()) {
            self.setNameMessage("Filename names ULog '{s}', but --ulog takes precedence; filename offset not applied", .{parsed.ulog_stem});
            return;
        }
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const log = findFilenameLog(io_handle, folder, video, parsed.ulog_stem, &buffer) orelse {
            self.setNameMessage("Filename names ULog '{s}.ulg', not found next to the video or in the folder; offset not applied", .{parsed.ulog_stem});
            return;
        };
        self.telemetry.setLogPath(log);
        if (!source.inspect(io_handle, telemetry.allocator, log) or !source.importSelected(io_handle, telemetry)) {
            self.setNameMessage("Filename ULog '{s}' could not be imported; offset not applied: {s}", .{ log, std.mem.sliceTo(&source.message, 0) });
            return;
        }
        for (folder.logs.paths.items, 0..) |path, i| {
            if (std.mem.eql(u8, path, log)) folder.logs.index = i;
        }
    }
    // Set after any import, which resets the offset to zero.
    telemetry.offset_seconds = parsed.offsetSeconds();
    self.setNameMessage("From filename: ULog '{s}', offset {d:.3} s", .{ parsed.ulog_stem, telemetry.offset_seconds });
}

fn pinnedLogActive(self: *const Ui) bool {
    const pinned = std.mem.sliceTo(&self.pinned_log, 0);
    const active = self.telemetry.log_source.active_path orelse return false;
    return pinned.len > 0 and std.mem.eql(u8, active, pinned);
}

/// `<stem>.ulg` beside the video first, then any scanned folder log with that stem.
fn findFilenameLog(io_handle: std.Io, folder: *const Folder, video: []const u8, stem: []const u8, buffer: []u8) ?[]const u8 {
    const dir = std.fs.path.dirname(video) orelse ".";
    if (std.fmt.bufPrint(buffer, "{s}/{s}.ulg", .{ dir, stem })) |candidate| {
        if (std.Io.Dir.cwd().statFile(io_handle, candidate, .{})) |stat| {
            if (stat.kind == .file) return candidate;
        } else |_| {}
    } else |_| {}
    for (folder.logs.paths.items) |path| {
        if (std.mem.eql(u8, sync_name.ulogStem(path), stem)) return path;
    }
    return null;
}

/// Shortcut handler: the rename needs the player, session and folder, so it
/// runs at the start of the next draw.
pub fn requestSaveSyncName(self: *Ui) void {
    self.save_name_requested = true;
}

/// The new file name for the loaded video, or null with the reason.
fn syncName(self: *const Ui, player: *const Player, telemetry: *const TelemetrySession, buffer: []u8) union(enum) { name: []const u8, unavailable: []const u8 } {
    const video = std.mem.sliceTo(&self.video_path, 0);
    if (!player.loaded or video.len == 0) return .{ .unavailable = "Load a video to save the offset in its file name" };
    const log = self.telemetry.log_source.active_path orelse return .{ .unavailable = "Import a ULog to save the offset in the video file name" };
    const name = sync_name.encode(buffer, video, sync_name.ulogStem(log), telemetry.offset_seconds) catch |err| return .{ .unavailable = switch (err) {
        error.InvalidUlogStem => "This ULog name cannot be encoded (empty, contains '__', or starts/ends with '_')",
        error.InvalidOffset => "The offset is out of range for a file name",
        error.NoSpaceLeft => "The new file name would be too long",
    } };
    if (std.mem.eql(u8, name, std.fs.path.basename(video))) return .{ .unavailable = "The video file name already holds this ULog and offset" };
    return .{ .name = name };
}

/// Renames the loaded video so its name encodes the active ULog and offset.
/// Never overwrites; mpv keeps playing the open file, and the stored paths
/// (path field, active video, folder snapshot) follow the new name.
fn saveSyncName(self: *Ui, player: *const Player, telemetry: *const TelemetrySession, io_handle: std.Io, folder: *Folder) void {
    var name_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const name = switch (self.syncName(player, telemetry, &name_buffer)) {
        .name => |name| name,
        .unavailable => |reason| return self.setNameMessage("Not renamed: {s}", .{reason}),
    };
    const video = std.mem.sliceTo(&self.video_path, 0);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const new_path = std.fmt.bufPrint(&path_buffer, "{s}{s}", .{ video[0 .. video.len - std.fs.path.basename(video).len], name }) catch
        return self.setNameMessage("Not renamed: the new path would be too long", .{});
    const cwd = std.Io.Dir.cwd();
    cwd.renamePreserve(video, cwd, new_path, io_handle) catch |err| return switch (err) {
        error.PathAlreadyExists => self.setNameMessage("Not renamed: '{s}' already exists", .{name}),
        else => self.setNameMessage("Not renamed ({s}): {s}", .{ @errorName(err), video }),
    };
    // Compare against the old path before the stored copy is overwritten.
    const folder_error: ?anyerror = if (folder.videos.renameEntry(telemetry.allocator, video, new_path)) |_| null else |err| err;
    storePath(&self.video_path, new_path);
    storePath(&self.path, new_path);
    if (folder_error) |err| {
        self.setNameMessage("Renamed video to '{s}', but the folder list could not be updated ({s})", .{ name, @errorName(err) });
    } else self.setNameMessage("Renamed video to '{s}'", .{name});
}

fn drawSyncName(self: *Ui, player: *const Player, telemetry: *const TelemetrySession, io_handle: std.Io, folder: *Folder) void {
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const result = self.syncName(player, telemetry, &buffer);
    c.ImGui_BeginDisabled(result != .name);
    if (c.ImGui_Button("Save offset to video file name (Ctrl+S)")) self.saveSyncName(player, telemetry, io_handle, folder);
    c.ImGui_EndDisabled();
    var line: [std.Io.Dir.max_path_bytes + 32]u8 = undefined;
    const text: [:0]const u8 = switch (result) {
        .name => |name| std.fmt.bufPrintZ(&line, "New name: {s}", .{name}) catch "New name (long)",
        .unavailable => |reason| std.fmt.bufPrintZ(&line, "{s}", .{reason}) catch "Unavailable",
    };
    c.ImGui_TextDisabled("%s", text.ptr);
    self.drawNameMessage();
}

fn drawNameMessage(self: *const Ui) void {
    if (self.name_message[0] != 0) c.ImGui_TextWrapped("%s", @as([*:0]const u8, &self.name_message));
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
fn refreshReview(self: *Ui, telemetry: *const TelemetrySession) void {
    if (self.review_revision != telemetry.revision) {
        self.review_revision = telemetry.revision;
        self.review_position = 0;
    }
    const end = @max(telemetry.endUs() orelse 0, self.telemetry.log_source.graphs.end_us);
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
pub fn draw(self: *Ui, player: *Player, telemetry: *TelemetrySession, io_handle: std.Io, folder: *Folder) bool {
    var quit = false;
    if (self.save_name_requested) {
        self.save_name_requested = false;
        self.saveSyncName(player, telemetry, io_handle, folder);
    }
    self.refreshReview(telemetry);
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
        // visible above the tabs; the Videos row lives in Playback and the
        // ULogs row in Telemetry, the tabs that act on them.
        if (folder.path) |path| c.ImGui_TextUnformatted(path);
        if (c.ImGui_BeginTabBar("main", 0)) {
            if (c.ImGui_BeginTabItem("Playback", null, 0)) {
                if (folder.path != null) {
                    if (drawFileArrows("Videos", "##videos", &folder.videos, player.loading)) |video| {
                        self.openVideo(player, telemetry, io_handle, folder, video);
                    }
                    c.ImGui_Separator();
                }
                _ = c.ImGui_InputText("Video path", &self.path, self.path.len, 0);
                c.ImGui_BeginDisabled(player.loading);
                if (c.ImGui_Button("Open")) self.openVideo(player, telemetry, io_handle, folder, std.mem.sliceTo(&self.path, 0));
                c.ImGui_EndDisabled();
                self.drawNameMessage();
                c.ImGui_Separator();
                if (player.loaded) {
                    self.drawVideoControls(player);
                } else {
                    // Without a video the transport controls are replaced by the
                    // telemetry review controls instead of staying disabled.
                    self.dragging = false;
                    c.ImGui_TextUnformatted(if (player.loading) "Loading video..." else "No video loaded: browsing telemetry only");
                    if (player.errorMessage().len > 0) c.ImGui_TextUnformatted(player.errorMessage());
                    self.drawReviewControls();
                }
                c.ImGui_EndTabItem();
            }
            if (c.ImGui_BeginTabItem("Telemetry", null, 0)) {
                if (folder.path != null) {
                    if (drawFileArrows("ULogs", "##logs", &folder.logs, false)) |log| {
                        self.telemetry.setLogPath(log);
                        if (self.telemetry.log_source.inspect(io_handle, telemetry.allocator, log)) {
                            _ = self.telemetry.log_source.importSelected(io_handle, telemetry);
                        }
                    }
                    c.ImGui_Separator();
                }
                self.telemetry.drawControls(telemetry, io_handle);
                c.ImGui_Separator();
                self.drawSyncName(player, telemetry, io_handle, folder);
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
        quit = c.ImGui_Button("Quit");
    }
    c.ImGui_End();
    const position = self.activePosition(player);
    self.telemetry.drawOverlay(telemetry, telemetry.snapshot(position), self.window_scale_ratio);
    self.window_scale_ratio = 1;
    if (self.show_graphs) self.drawGraphs(player, telemetry, position);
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
        c.ImGui_TextUnformatted("Press ? again to hide this list.");
        c.ImGui_Separator();
        for (Shortcuts.help_lines) |line| c.ImGui_BulletText("%s", line.ptr);
        c.ImGui_Separator();
        c.ImGui_TextDisabled("Shortcuts are suppressed only while typing in a text field.");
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

    const can_seek = player.seekable and player.duration != null and player.duration.? > 0;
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
    c.ImGui_TextUnformatted(if (player.eof) "End of video" else if (player.seeking) "Seeking..." else if (player.paused) "Paused" else "Playing");
    if (player.errorMessage().len > 0) c.ImGui_TextUnformatted(player.errorMessage());
}

fn drawScaleControls(self: *Ui) void {
    c.ImGui_PushID("scale");
    defer c.ImGui_PopID();
    var buffer: [48]u8 = undefined;
    c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "UI scale {d:.2}x", .{self.ui_scale}) catch unreachable);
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
    c.ImGui_TextUnformatted("Browsing telemetry without a video");
    var preview: f32 = @floatCast(self.review_position);
    _ = c.ImGui_SliderFloat("Telemetry position", &preview, 0, @floatCast(self.review_duration));
    self.seekReview(preview);
    if (c.ImGui_Button("-5 s")) self.nudgeReview(-5);
    c.ImGui_SameLine();
    if (c.ImGui_Button("+5 s")) self.nudgeReview(5);
    c.ImGui_SameLine();
    var buffer: [96]u8 = undefined;
    c.ImGui_TextUnformatted(std.fmt.bufPrintZ(&buffer, "{d:.2} / {d:.2} s", .{ self.review_position, self.review_duration }) catch unreachable);
    c.ImGui_TextUnformatted("Arrow keys and graph click/drag also move this position");
}

fn drawGraphs(self: *Ui, player: *Player, telemetry: *TelemetrySession, position: ?f64) void {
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
        const source = &self.telemetry.log_source;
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
        std.fmt.bufPrintZ(&buffer, "{d}/{d}: {s}", .{ files.index + 1, files.paths.items.len, std.fs.path.basename(path) }) catch "Selected file (long name)"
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
    defer ui.telemetry.deinit(a);
    var session: TelemetrySession = .{ .allocator = a };
    defer session.deinit();

    ui.refreshReview(&session);
    try std.testing.expectEqual(@as(f64, 0), ui.review_duration);

    try session.replace(.airspeed, try testStream(f32, a, "air", &.{
        .{ .timestamp_us = 1_000_000, .value = 4, .valid = true },
        .{ .timestamp_us = 4_000_000, .value = 5, .valid = true },
    }));
    ui.refreshReview(&session);
    try std.testing.expectEqual(@as(f64, 3), ui.review_duration);

    ui.nudgeReview(10);
    try std.testing.expectEqual(@as(f64, 3), ui.review_position);
    ui.nudgeReview(-10);
    try std.testing.expectEqual(@as(f64, 0), ui.review_position);
    ui.seekReview(std.math.nan(f64));
    try std.testing.expectEqual(@as(f64, 0), ui.review_position);

    var graphs_set: Graphs.Set = .{};
    try graphs_set.series.append(a, .{ .group = .vibration, .label = try a.dupeZ(u8, "vib") });
    graphs_set.end_us = 6_000_000;
    ui.telemetry.log_source.graphs = graphs_set;
    ui.refreshReview(&session);
    try std.testing.expectEqual(@as(f64, 5), ui.review_duration);
    ui.seekReview(4);
    try std.testing.expectEqual(@as(f64, 4), ui.review_position);

    try session.replace(.airspeed, try testStream(f32, a, "air", &.{.{ .timestamp_us = 1_000_000, .value = 4, .valid = true }}));
    ui.refreshReview(&session);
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
