//! A non-recursive, deterministic snapshot of videos and logs in a folder.
const std = @import("std");
const Folder = @This();

path: ?[:0]const u8 = null,
videos: Files = .{},
logs: Files = .{},

pub const Files = struct {
    paths: std.ArrayList([:0]const u8) = .empty,
    index: usize = 0,

    pub fn current(self: *const Files) ?[:0]const u8 {
        return if (self.paths.items.len == 0) null else self.paths.items[self.index];
    }

    pub fn step(self: *Files, forward: bool) ?[:0]const u8 {
        const count = self.paths.items.len;
        if (count == 0) return null;
        self.index = if (forward) (self.index + 1) % count else if (self.index == 0) count - 1 else self.index - 1;
        return self.current();
    }

    /// Replaces `old` by `new` after a rename on disk, keeping the list sorted
    /// and the cursor on the same file. Returns false when `old` is not listed.
    pub fn renameEntry(self: *Files, a: std.mem.Allocator, old: []const u8, new: []const u8) !bool {
        for (self.paths.items) |*entry| {
            if (!std.mem.eql(u8, entry.*, old)) continue;
            const owned = try a.dupeSentinel(u8, new, 0);
            a.free(entry.*);
            entry.* = owned;
            const current_entry = self.paths.items[self.index].ptr;
            std.mem.sort([:0]const u8, self.paths.items, {}, lessThan);
            for (self.paths.items, 0..) |path, i| {
                if (path.ptr == current_entry) self.index = i;
            }
            return true;
        }
        return false;
    }

    fn deinit(self: *Files, a: std.mem.Allocator) void {
        for (self.paths.items) |p| a.free(p);
        self.paths.deinit(a);
        self.* = .{};
    }
};

pub fn deinit(self: *Folder, a: std.mem.Allocator) void {
    self.videos.deinit(a);
    self.logs.deinit(a);
    if (self.path) |p| a.free(p);
    self.* = .{};
}

pub fn scan(io: std.Io, a: std.mem.Allocator, path: []const u8) !Folder {
    const dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const len = try dir.realPath(io, &buffer);
    var result: Folder = .{ .path = try a.dupeSentinel(u8, buffer[0..len], 0) };
    errdefer result.deinit(a);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        // Include symlinks to regular files, but never descend into directories.
        const kind = if (entry.kind == .sym_link or entry.kind == .unknown)
            (try dir.statFile(io, entry.name, .{})).kind
        else
            entry.kind;
        if (kind != .file) continue;
        const ext = std.Io.Dir.path.extension(entry.name);
        const files = if (isUlogPath(entry.name)) &result.logs else if (isVideo(ext)) &result.videos else continue;
        const joined = try std.Io.Dir.path.join(a, &.{ result.path.?, entry.name });
        defer a.free(joined);
        const owned = try a.dupeSentinel(u8, joined, 0);
        errdefer a.free(owned);
        try files.paths.append(a, owned);
    }
    std.mem.sort([:0]const u8, result.videos.paths.items, {}, lessThan);
    std.mem.sort([:0]const u8, result.logs.paths.items, {}, lessThan);
    return result;
}

pub fn isUlogPath(path: []const u8) bool {
    return std.ascii.eqlIgnoreCase(std.Io.Dir.path.extension(path), ".ulg");
}

fn lessThan(_: void, a: [:0]const u8, b: [:0]const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn isVideo(ext: []const u8) bool {
    for ([_][]const u8{ ".mp4", ".mov", ".mkv", ".avi", ".webm", ".m4v", ".mpg", ".mpeg", ".mts", ".m2ts", ".ts", ".ogv", ".3gp" }) |candidate| {
        if (std.ascii.eqlIgnoreCase(ext, candidate)) return true;
    }
    return false;
}

test "folder scanning filters files, sorts names and cycles independently" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "b video.mp4", "a.MOV", "z.ulg", "a.ULG", "notes.txt", "audio.mp3" }) |name| {
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "" });
    }
    try tmp.dir.createDir(io, "nested.mp4", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "nested.mp4/hidden.mp4", .data = "" });
    const path = try tmp.dir.realPathFileAlloc(io, ".", a);
    defer a.free(path);
    var folder = try scan(io, a, path);
    defer folder.deinit(a);
    try std.testing.expectEqual(@as(usize, 2), folder.videos.paths.items.len);
    try std.testing.expectEqual(@as(usize, 2), folder.logs.paths.items.len);
    try std.testing.expectEqualStrings("a.MOV", std.Io.Dir.path.basename(folder.videos.current().?));
    try std.testing.expectEqualStrings("b video.mp4", std.Io.Dir.path.basename(folder.videos.step(false).?));
    try std.testing.expectEqualStrings("a.MOV", std.Io.Dir.path.basename(folder.videos.step(true).?));
    try std.testing.expectEqualStrings("a.ULG", std.Io.Dir.path.basename(folder.logs.current().?));
    try std.testing.expectEqualStrings("z.ulg", std.Io.Dir.path.basename(folder.logs.step(true).?));
    try std.testing.expectEqualStrings("a.ULG", std.Io.Dir.path.basename(folder.logs.step(true).?));
    try std.testing.checkAllAllocationFailures(a, scanAndFree, .{path});
}

fn scanAndFree(a: std.mem.Allocator, path: []const u8) !void {
    var folder = try scan(std.testing.io, a, path);
    defer folder.deinit(a);
}

test "empty and single-file lists cycle safely" {
    var files: Files = .{};
    try std.testing.expect(files.current() == null);
    try std.testing.expect(files.step(false) == null);
    try std.testing.expect(files.step(true) == null);
    try files.paths.append(std.testing.allocator, "only.mp4");
    defer files.paths.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("only.mp4", files.step(true).?);
    try std.testing.expectEqualStrings("only.mp4", files.step(false).?);
}

test "renamed entries stay sorted and keep the cursor on the same file" {
    const a = std.testing.allocator;
    var files: Files = .{};
    defer files.deinit(a);
    for ([_][]const u8{ "/v/a.mp4", "/v/b.mp4", "/v/c.mp4" }) |path| try files.paths.append(a, try a.dupeSentinel(u8, path, 0));
    files.index = 0;
    try std.testing.expect(try files.renameEntry(a, "/v/a.mp4", "/v/d__log__off+1.000s.mp4"));
    try std.testing.expectEqualStrings("/v/d__log__off+1.000s.mp4", files.current().?);
    try std.testing.expectEqual(@as(usize, 2), files.index);
    try std.testing.expectEqualStrings("/v/b.mp4", files.step(true).?);
    // Renaming another entry keeps the cursor on the current file.
    try std.testing.expect(try files.renameEntry(a, "/v/c.mp4", "/v/0.mp4"));
    try std.testing.expectEqualStrings("/v/b.mp4", files.current().?);
    try std.testing.expectEqualStrings("/v/0.mp4", files.paths.items[0]);
    try std.testing.expect(!try files.renameEntry(a, "/v/missing.mp4", "/v/x.mp4"));
}

test "ulog path detection is case-insensitive and extension-based" {
    try std.testing.expect(isUlogPath("flight.ulg"));
    try std.testing.expect(isUlogPath("FLIGHT.ULG"));
    try std.testing.expect(isUlogPath("dir/log 2.ulg"));
    try std.testing.expect(!isUlogPath("video.mp4"));
    try std.testing.expect(!isUlogPath("flight.ulg.bak"));
    try std.testing.expect(!isUlogPath("ulg"));
    try std.testing.expect(!isUlogPath(""));
}

test "empty and log-only folders are valid snapshots" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realPathFileAlloc(io, ".", a);
    defer a.free(path);
    var empty = try scan(io, a, path);
    defer empty.deinit(a);
    try std.testing.expect(empty.videos.current() == null);
    try std.testing.expect(empty.logs.current() == null);
    try tmp.dir.writeFile(io, .{ .sub_path = "only.ulg", .data = "" });
    var logs = try scan(io, a, path);
    defer logs.deinit(a);
    try std.testing.expect(logs.videos.current() == null);
    try std.testing.expectEqualStrings("only.ulg", std.Io.Dir.path.basename(logs.logs.current().?));
}
