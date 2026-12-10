//! Application state that is not UI: the active telemetry session and its ULog
//! provenance, the scanned folder, the loaded video path and the startup and
//! file-name sync rules. It never touches mpv, OpenGL or ImGui, so the review
//! UI and headless consumers (for example a future video export) share it.
const std = @import("std");
const Args = @import("args.zig").Args;
const Folder = @import("folder.zig");
const Session = @import("telemetry/session.zig");
const LogSource = @import("telemetry/log_source.zig");
const sync_name = @import("sync_name.zig");
const Workspace = @This();

pub const PathBuffer = [4096:0]u8;

allocator: std.mem.Allocator,
io: std.Io,
session: Session,
log_source: LogSource = .{},
folder: Folder = .{},
/// The video handed to mpv, kept in step with sync renames. Empty: no video.
video_path: PathBuffer = @splat(0),
/// The editable ULog path field; every log import attempt points it at its log.
log_path: PathBuffer = @splat(0),
/// The --ulog path. While it is the active log, a video filename's ULog never
/// replaces it; the filename's offset applies only when the stems match.
pinned_log: PathBuffer = @splat(0),
/// Result of the last filename load or sync rename.
message: [1024:0]u8 = @splat(0),
/// True when the current video's file-name offset was applied (sync suffix parsed and its
/// log active). Reset on every openVideo. Export requires it or an explicit --offset.
filename_offset_applied: bool = false,

pub fn init(allocator: std.mem.Allocator, io: std.Io) Workspace {
    return .{ .allocator = allocator, .io = io, .session = .{ .allocator = allocator } };
}

pub fn deinit(self: *Workspace) void {
    self.log_source.deinit(self.allocator);
    self.session.deinit();
    self.folder.deinit(self.allocator);
}

/// Copies a path into a fixed buffer, truncating; the source may alias it.
pub fn storePath(buffer: *PathBuffer, path: []const u8) void {
    const len = @min(path.len, buffer.len - 1);
    std.mem.copyForwards(u8, buffer[0..len], path[0..len]);
    buffer[len] = 0;
}

pub fn videoPath(self: *const Workspace) ?[:0]const u8 {
    const path = std.mem.sliceTo(&self.video_path, 0);
    return if (path.len == 0) null else path;
}

/// Resolves the command line before the first frame: a folder argument is
/// scanned, a positional `.ulg` is a log (never a video) and an explicit --ulog
/// wins over it. The startup log is strict (instance 0, failure aborts). The
/// first video then applies its filename sync, and only without an active log
/// does the folder's first log get a lenient import (skippable with the arrows).
/// mpv is not involved: the caller loads `videoPath()` afterwards. On
/// error.ULogStartupImportFailed the reason is in `log_source.message`.
pub fn startup(self: *Workspace, options: Args) !void {
    var video_path = options.path;
    var startup_log = options.ulog;
    if (options.path) |path| {
        const stat = try std.Io.Dir.cwd().statFile(self.io, path, .{});
        if (stat.kind == .directory) {
            self.folder = try Folder.scan(self.io, self.allocator, path);
            video_path = self.folder.videos.current();
        } else if (Folder.isUlogPath(path)) {
            video_path = null;
            if (startup_log == null) {
                startup_log = path;
            } else std.log.info("Positional ULog '{s}' ignored; --ulog takes precedence", .{path});
        }
        if (options.start_seconds != null and video_path == null) return error.NoVideoForStartupSeek;
    }
    if (options.ulog) |path| storePath(&self.pinned_log, path);
    if (startup_log) |path| {
        if (!self.importLog(path)) return error.ULogStartupImportFailed;
    }
    if (video_path) |path| {
        _ = self.openVideo(path);
        if (self.message[0] != 0) std.log.info("{s}", .{std.mem.sliceTo(&self.message, 0)});
    }
    if (self.log_source.active_path == null) if (self.folder.logs.current()) |path| {
        if (!self.importLog(path)) std.log.err("{s}", .{std.mem.sliceTo(&self.log_source.message, 0)});
    };
}

/// Points the ULog path field at `path`, inspects it and imports the default
/// (instance 0) selection. Failure keeps the active telemetry and offset.
pub fn importLog(self: *Workspace, path: []const u8) bool {
    storePath(&self.log_path, path);
    return self.log_source.inspect(self.io, self.allocator, path) and self.log_source.importSelected(self.io, &self.session);
}

/// Every video load goes through here: records the active path and applies a
/// sync suffix (ULog and offset) found in the file name. Returns false for an
/// empty path, which loads nothing.
pub fn openVideo(self: *Workspace, path: []const u8) bool {
    if (path.len == 0) return false;
    storePath(&self.video_path, path);
    self.filename_offset_applied = false;
    self.applyFilenameSync(std.mem.sliceTo(&self.video_path, 0));
    return true;
}

fn setMessage(self: *Workspace, comptime format: []const u8, args: anytype) void {
    _ = std.fmt.bufPrintZ(&self.message, format, args) catch {
        const truncated = "(message truncated)";
        @memcpy(self.message[0..truncated.len], truncated);
        self.message[truncated.len] = 0;
    };
}

/// Imports the ULog named by the video's sync suffix (unless it is already
/// active or --ulog is pinned) and then sets the encoded offset. Any failure
/// keeps the current telemetry and offset and only reports a message.
fn applyFilenameSync(self: *Workspace, video: []const u8) void {
    self.message[0] = 0;
    const parsed = sync_name.parse(video) orelse return;
    const active_matches = if (self.log_source.active_path) |active| std.mem.eql(u8, sync_name.ulogStem(active), parsed.ulog_stem) else false;
    if (!active_matches) {
        if (self.pinnedLogActive()) {
            self.setMessage("Filename names ULog '{s}', but --ulog takes precedence; filename offset not applied", .{parsed.ulog_stem});
            return;
        }
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const log = self.findFilenameLog(video, parsed.ulog_stem, &buffer) orelse {
            self.setMessage("Filename names ULog '{s}.ulg', not found next to the video or in the folder; offset not applied", .{parsed.ulog_stem});
            return;
        };
        if (!self.importLog(log)) {
            self.setMessage("Filename ULog '{s}' could not be imported; offset not applied: {s}", .{ log, std.mem.sliceTo(&self.log_source.message, 0) });
            return;
        }
        for (self.folder.logs.paths.items, 0..) |path, i| {
            if (std.mem.eql(u8, path, log)) self.folder.logs.index = i;
        }
    }
    // Set after any import, which resets the offset to zero.
    self.session.offset_seconds = parsed.offsetSeconds();
    self.filename_offset_applied = true;
    self.setMessage("From filename: ULog '{s}', offset {d:.3} s", .{ parsed.ulog_stem, self.session.offset_seconds });
}

fn pinnedLogActive(self: *const Workspace) bool {
    const pinned = std.mem.sliceTo(&self.pinned_log, 0);
    const active = self.log_source.active_path orelse return false;
    return pinned.len > 0 and std.mem.eql(u8, active, pinned);
}

/// `<stem>.ulg` beside the video first, then any scanned folder log with that stem.
fn findFilenameLog(self: *const Workspace, video: []const u8, stem: []const u8, buffer: []u8) ?[]const u8 {
    const dir = std.fs.path.dirname(video) orelse ".";
    if (std.fmt.bufPrint(buffer, "{s}/{s}.ulg", .{ dir, stem })) |candidate| {
        if (std.Io.Dir.cwd().statFile(self.io, candidate, .{})) |stat| {
            if (stat.kind == .file) return candidate;
        } else |_| {}
    } else |_| {}
    for (self.folder.logs.paths.items) |path| {
        if (std.mem.eql(u8, sync_name.ulogStem(path), stem)) return path;
    }
    return null;
}

pub const SyncName = union(enum) { name: []const u8, unavailable: []const u8 };

/// The new file name for the loaded video, or null with the reason.
pub fn syncName(self: *const Workspace, video_loaded: bool, buffer: []u8) SyncName {
    const video = self.videoPath() orelse "";
    if (!video_loaded or video.len == 0) return .{ .unavailable = "Load a video to save the offset in its file name" };
    const log = self.log_source.active_path orelse return .{ .unavailable = "Import a ULog to save the offset in the video file name" };
    const name = sync_name.encode(buffer, video, sync_name.ulogStem(log), self.session.offset_seconds) catch |err| return .{ .unavailable = switch (err) {
        error.InvalidUlogStem => "This ULog name cannot be encoded (empty, contains '__', or starts/ends with '_')",
        error.InvalidOffset => "The offset is out of range for a file name",
        error.NoSpaceLeft => "The new file name would be too long",
    } };
    if (std.mem.eql(u8, name, std.fs.path.basename(video))) return .{ .unavailable = "The video file name already holds this ULog and offset" };
    return .{ .name = name };
}

/// Renames the loaded video so its name encodes the active ULog and offset.
/// Never overwrites; mpv keeps playing the open file, and the active video path
/// and folder snapshot follow the new name. Returns true when renamed.
pub fn saveSyncName(self: *Workspace, video_loaded: bool) bool {
    var name_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const name = switch (self.syncName(video_loaded, &name_buffer)) {
        .name => |name| name,
        .unavailable => |reason| {
            self.setMessage("Not renamed: {s}", .{reason});
            return false;
        },
    };
    const video = std.mem.sliceTo(&self.video_path, 0);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const new_path = std.fmt.bufPrint(&path_buffer, "{s}{s}", .{ video[0 .. video.len - std.fs.path.basename(video).len], name }) catch {
        self.setMessage("Not renamed: the new path would be too long", .{});
        return false;
    };
    const cwd = std.Io.Dir.cwd();
    cwd.renamePreserve(video, cwd, new_path, self.io) catch |err| {
        switch (err) {
            error.PathAlreadyExists => self.setMessage("Not renamed: '{s}' already exists", .{name}),
            else => self.setMessage("Not renamed ({s}): {s}", .{ @errorName(err), video }),
        }
        return false;
    };
    // Compare against the old path before the stored copy is overwritten.
    const folder_error: ?anyerror = if (self.folder.videos.renameEntry(self.allocator, video, new_path)) |_| null else |err| err;
    storePath(&self.video_path, new_path);
    if (folder_error) |err| {
        self.setMessage("Renamed video to '{s}', but the folder list could not be updated ({s})", .{ name, @errorName(err) });
    } else self.setMessage("Renamed video to '{s}'", .{name});
    return true;
}

fn testWorkspace() Workspace {
    return init(std.testing.allocator, std.testing.io);
}

test "a plain video name stores the path and leaves telemetry alone" {
    var ws = testWorkspace();
    defer ws.deinit();
    try std.testing.expect(!ws.openVideo(""));
    try std.testing.expect(ws.videoPath() == null);
    ws.session.offset_seconds = 2;
    try std.testing.expect(ws.openVideo("videos/PXL_1.mp4"));
    try std.testing.expectEqualStrings("videos/PXL_1.mp4", ws.videoPath().?);
    try std.testing.expectEqual(@as(u8, 0), ws.message[0]);
    try std.testing.expectEqual(@as(f64, 2), ws.session.offset_seconds);
}

test "filename sync without its log keeps the offset and reports why" {
    var ws = testWorkspace();
    defer ws.deinit();
    ws.session.offset_seconds = 2;
    try std.testing.expect(ws.openVideo("/nonexistent-dir/v__missing_log__off+1.500s.mp4"));
    try std.testing.expectEqual(@as(f64, 2), ws.session.offset_seconds);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.sliceTo(&ws.message, 0), "not found") != null);
}

test "pinned --ulog wins over the filename log; matching stems take the offset" {
    var ws = testWorkspace();
    defer ws.deinit();
    ws.log_source.active_path = try ws.allocator.dupe(u8, "logs/pinned.ulg");
    storePath(&ws.pinned_log, "logs/pinned.ulg");
    _ = ws.openVideo("v__other__off+1.000s.mp4");
    try std.testing.expectEqual(@as(f64, 0), ws.session.offset_seconds);
    try std.testing.expect(std.mem.indexOf(u8, std.mem.sliceTo(&ws.message, 0), "takes precedence") != null);
    _ = ws.openVideo("v__pinned__off-0.250s.mp4");
    try std.testing.expectEqual(@as(f64, -0.25), ws.session.offset_seconds);
}

test "filename_offset_applied is set only when the name's offset applies" {
    var ws = testWorkspace();
    defer ws.deinit();
    ws.log_source.active_path = try ws.allocator.dupe(u8, "logs/pinned.ulg");
    storePath(&ws.pinned_log, "logs/pinned.ulg");
    _ = ws.openVideo("v__pinned__off-0.250s.mp4");
    try std.testing.expect(ws.filename_offset_applied);
    _ = ws.openVideo("v__other__off+1.000s.mp4");
    try std.testing.expect(!ws.filename_offset_applied);
    _ = ws.openVideo("v__pinned__off-0.250s.mp4");
    _ = ws.openVideo("plain.mp4");
    try std.testing.expect(!ws.filename_offset_applied);
}

test "sync name needs a loaded video and an active log" {
    var ws = testWorkspace();
    defer ws.deinit();
    var buffer: [256]u8 = undefined;
    try std.testing.expect(ws.syncName(false, &buffer) == .unavailable);
    _ = ws.openVideo("dir/PXL_1.mp4");
    try std.testing.expect(ws.syncName(true, &buffer) == .unavailable);
    ws.log_source.active_path = try ws.allocator.dupe(u8, "dir/log_14.ulg");
    ws.session.offset_seconds = 12.345;
    try std.testing.expectEqualStrings("PXL_1__log_14__off+12.345s.mp4", ws.syncName(true, &buffer).name);
    try std.testing.expect(!ws.saveSyncName(false));
}

test "startup rejects a failing explicit log and a seek without a video" {
    var ws = testWorkspace();
    defer ws.deinit();
    try std.testing.expectError(error.ULogStartupImportFailed, ws.startup(.{ .ulog = "/nonexistent-dir/missing.ulg" }));
    try std.testing.expectEqualStrings("/nonexistent-dir/missing.ulg", std.mem.sliceTo(&ws.log_path, 0));

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "only.ulg", .data = "" });
    const dir = try tmp.dir.realPathFileAlloc(std.testing.io, ".", ws.allocator);
    defer ws.allocator.free(dir);
    const log = try std.fs.path.join(ws.allocator, &.{ dir, "only.ulg" });
    defer ws.allocator.free(log);
    try std.testing.expectError(error.NoVideoForStartupSeek, ws.startup(.{ .path = log, .start_seconds = 1 }));
}
