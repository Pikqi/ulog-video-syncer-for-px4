//! A video export started from the GUI: runs this same executable with
//! `--export` as a child process, so the export gets its own GL context, mpv
//! player, frame loop and signal handling while the GUI stays responsive.
//! Owns the child, reads its stderr without blocking (non-blocking pipe,
//! polled once per UI frame), parses progress, error and summary lines, and
//! keeps the outcome until the next start or dismissal.
//!
//! No ImGui, GL or mpv, and no imports from `src/export/`: the GUI never links
//! the export code paths in-process. The progress line format comes from
//! `export/range.zig` `formatProgress`; `export_tests.zig` checks that
//! `parseProgress` reads what it writes.
const std = @import("std");
const linux = std.os.linux;
const ExportJob = @This();

pub const State = enum { idle, running, succeeded, cancelled, failed };

pub const Progress = struct { frames: u64, expected: u64, percent: u8 };

pub const tail_lines = 20;
const line_capacity = 512;
const path_capacity = 4096;

state: State = .idle,
child: ?std.process.Child = null,
cancel_requested: bool = false,
output: [path_capacity]u8 = undefined,
output_len: usize = 0,
progress: ?Progress = null,
/// The latest progress line, without the log level prefix.
progress_text: [line_capacity]u8 = undefined,
progress_text_len: usize = 0,
/// Frame count from the child's `export: done, N frames` line.
done_frames: ?u64 = null,
/// `error: ...` lines from the child, verbatim, newline separated.
errors: [4096]u8 = undefined,
errors_len: usize = 0,
/// The outcome summary shown above the error lines.
summary: [path_capacity + 128]u8 = undefined,
summary_len: usize = 0,
/// The last stderr lines (the child's log and ffmpeg's messages), a ring.
tail: [tail_lines][line_capacity]u8 = undefined,
tail_lens: [tail_lines]usize = @splat(0),
tail_next: usize = 0,
tail_count: usize = 0,
/// An incomplete stderr line carried to the next read.
pending: [line_capacity]u8 = undefined,
pending_len: usize = 0,
pending_overflow: bool = false,
/// Position inside an ANSI escape sequence, which may span reads. Zig colors
/// std.log output even on a pipe when CLICOLOR_FORCE is set in the
/// environment the export inherits; colors are dropped before parsing.
escape: enum { none, esc, csi } = .none,

pub const Request = struct {
    video: []const u8,
    ulog: []const u8,
    offset_seconds: f64,
};

pub const OutputError = error{ InvalidUlogName, NameTooLong, NoFreeName };

/// Numbered names tried after `<stem>.mp4`: `<stem>-2.mp4` .. `<stem>-999.mp4`.
pub const max_output_number = 999;

/// The first free `<directory of the video>/<ULog stem>[-N].mp4` (the export
/// always writes H.264 MP4): the plain name, then `-2`, `-3`, ... up to
/// `max_output_number`. `taken.exists(path)` answers whether a path is in
/// use; the loaded video's own name is always skipped, so the source is never
/// a candidate. Pure apart from `taken`.
pub fn outputPath(buffer: []u8, video: []const u8, ulog: []const u8, taken: anytype) OutputError![]const u8 {
    const stem = std.Io.Dir.path.stem(std.Io.Dir.path.basename(ulog));
    if (stem.len == 0) return error.InvalidUlogName;
    const dir = std.Io.Dir.path.dirname(video);
    var number: u32 = 1;
    while (number <= max_output_number) : (number += 1) {
        var suffix: [16]u8 = undefined;
        const tail = if (number == 1) "" else std.mem.print(&suffix, "-{d}", .{number}) catch unreachable;
        const path = (if (dir) |d|
            std.mem.print(buffer, "{s}/{s}{s}.mp4", .{ d, stem, tail })
        else
            std.mem.print(buffer, "{s}{s}.mp4", .{ stem, tail })) catch return error.NameTooLong;
        if (std.mem.eql(u8, std.Io.Dir.path.basename(path), std.Io.Dir.path.basename(video))) continue;
        if (!taken.exists(path)) return path;
    }
    return error.NoFreeName;
}

/// `outputPath`'s `taken` for the real file system: anything that can be
/// stat'ed, or that cannot be checked, counts as taken.
pub const FileSystem = struct {
    io: std.Io,
    pub fn exists(self: FileSystem, path: []const u8) bool {
        _ = std.Io.Dir.cwd().statFile(self.io, path, .{}) catch |err| return err != error.FileNotFound;
        return true;
    }
};

/// Argument values starting with `-` would read as options; `./` keeps a
/// relative path meaning the same file.
fn pathArg(buffer: []u8, path: []const u8) ![]const u8 {
    if (path.len == 0 or path[0] != '-') return path;
    return std.mem.print(buffer, "./{s}", .{path});
}

pub const ArgvBuffers = struct {
    output: [path_capacity + 2]u8 = undefined,
    ulog: [path_capacity + 2]u8 = undefined,
    video: [path_capacity + 2]u8 = undefined,
    offset: [64]u8 = undefined,
    argv: [9][]const u8 = undefined,
};

/// `<exe> --export <output> --ulog <log> --offset <s> -- <video>`. The offset
/// is passed explicitly so the export uses exactly the GUI's current value,
/// saved in the video name or not.
pub fn buildArgv(b: *ArgvBuffers, exe: []const u8, output: []const u8, request: Request) ![]const []const u8 {
    b.argv = .{
        exe,
        "--export",
        try pathArg(&b.output, output),
        "--ulog",
        try pathArg(&b.ulog, request.ulog),
        "--offset",
        try std.mem.print(&b.offset, "{d:.6}", .{request.offset_seconds}),
        "--",
        request.video,
    };
    return &b.argv;
}

pub fn outputSlice(self: *const ExportJob) []const u8 {
    return self.output[0..self.output_len];
}
pub fn summaryText(self: *const ExportJob) []const u8 {
    return self.summary[0..self.summary_len];
}
pub fn errorText(self: *const ExportJob) []const u8 {
    return self.errors[0..self.errors_len];
}
pub fn progressText(self: *const ExportJob) []const u8 {
    return self.progress_text[0..self.progress_text_len];
}
/// The i-th of the retained stderr lines, oldest first.
pub fn tailLine(self: *const ExportJob, i: usize) []const u8 {
    const index = (self.tail_next + tail_lines - self.tail_count + i) % tail_lines;
    return self.tail[index][0..self.tail_lens[index]];
}

pub fn running(self: *const ExportJob) bool {
    return self.state == .running;
}

fn reset(self: *ExportJob) void {
    std.debug.assert(self.child == null);
    self.* = .{};
}

/// Clears a finished outcome; nothing to do while running.
pub fn dismiss(self: *ExportJob) void {
    if (self.state != .running) self.reset();
}

fn setSummary(self: *ExportJob, comptime format: []const u8, args: anytype) void {
    if (std.mem.print(&self.summary, format, args)) |text| {
        self.summary_len = text.len;
    } else |_| {
        const truncated = "(message truncated)";
        @memcpy(self.summary[0..truncated.len], truncated);
        self.summary_len = truncated.len;
    }
}

fn fail(self: *ExportJob, comptime format: []const u8, args: anytype) void {
    self.state = .failed;
    self.setSummary(format, args);
}

/// Checks the target, then spawns the export. Every refusal or spawn failure
/// sets `state = .failed` with the reason in the summary; returns whether it
/// started.
pub fn start(self: *ExportJob, io: std.Io, request: Request) bool {
    if (self.running()) return false;
    self.reset();
    var exe_buffer: [path_capacity]u8 = undefined;
    const exe_len = std.process.executablePath(io, &exe_buffer) catch |err| {
        self.fail("Cannot find this program's executable to run the export: {s}", .{@errorName(err)});
        return false;
    };
    return self.startWith(io, exe_buffer[0..exe_len], request);
}

/// `start` with an explicit executable (tests use a stand-in).
pub fn startWith(self: *ExportJob, io: std.Io, exe: []const u8, request: Request) bool {
    if (self.running()) return false;
    self.reset();
    // Chosen right before spawning: a just-finished export may have taken
    // the name shown a moment ago. The export itself still refuses an
    // existing output, so a race can fail but never overwrite.
    const output = outputPath(&self.output, request.video, request.ulog, FileSystem{ .io = io }) catch |err| {
        self.failOutput(err, request.ulog);
        return false;
    };
    self.output_len = output.len;
    var buffers: ArgvBuffers = .{};
    const argv = buildArgv(&buffers, exe, output, request) catch {
        self.fail("The export arguments would be too long", .{});
        return false;
    };
    // Same process group: a terminal Ctrl-C also reaches the export, which
    // then stops cleanly and keeps its partial output.
    var child = std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = .pipe }) catch |err| {
        self.fail("Could not start the export: {s}", .{@errorName(err)});
        return false;
    };
    const fd = child.stderr.?.handle;
    const flags = linux.fcntl(fd, linux.F.GETFL, 0);
    const nonblock: u32 = @bitCast(linux.O{ .NONBLOCK = true });
    if (linux.errno(flags) != .SUCCESS or linux.errno(linux.fcntl(fd, linux.F.SETFL, flags | nonblock)) != .SUCCESS) {
        child.kill(io);
        self.fail("Could not read the export's messages (fcntl failed)", .{});
        return false;
    }
    self.child = child;
    self.state = .running;
    self.setSummary("Exporting to {s}", .{output});
    return true;
}

fn failOutput(self: *ExportJob, err: OutputError, ulog: []const u8) void {
    switch (err) {
        error.InvalidUlogName => self.fail("The ULog name gives no output name: '{s}'", .{ulog}),
        error.NameTooLong => self.fail("The output path would be too long", .{}),
        error.NoFreeName => self.fail("No free output name: '{s}.mp4' and -2 .. -{d} all exist beside the video; delete or move some", .{ std.Io.Dir.path.stem(std.Io.Dir.path.basename(ulog)), max_output_number }),
    }
}

/// SIGINT: the export closes ffmpeg cleanly, keeps the partial file and
/// exits with 130.
pub fn cancel(self: *ExportJob) void {
    const child = self.child orelse return;
    if (child.id) |pid| std.posix.kill(pid, .INT) catch {};
    self.cancel_requested = true;
}

/// Once per UI frame: drains stderr and reaps the child when it has exited.
pub fn poll(self: *ExportJob, io: std.Io) void {
    if (self.child == null) return;
    self.drain();
    if (self.exited()) {
        // The pipe may still hold the last lines written before the exit.
        self.drain();
        self.finish(io);
    }
}

/// Without reaping: true once the child has terminated.
fn exited(self: *ExportJob) bool {
    const pid = self.child.?.id orelse return true;
    var info = std.mem.zeroes(linux.siginfo_t);
    const rc = linux.waitid(.PID, pid, &info, linux.W.EXITED | linux.W.NOHANG | linux.W.NOWAIT, null);
    if (linux.errno(rc) != .SUCCESS) return true;
    return @backingInt(info.signo) != 0;
}

fn drain(self: *ExportJob) void {
    const stderr = self.child.?.stderr orelse return;
    var buffer: [4096]u8 = undefined;
    while (true) {
        const n = std.posix.read(stderr.handle, &buffer) catch return;
        if (n == 0) return;
        self.feed(buffer[0..n]);
    }
}

/// Splits stderr bytes into lines without ANSI escape sequences; a line
/// longer than the buffer is cut.
pub fn feed(self: *ExportJob, bytes: []const u8) void {
    for (bytes) |byte| {
        switch (self.escape) {
            .none => if (byte == 0x1b) {
                self.escape = .esc;
                continue;
            },
            // ESC [ starts a CSI sequence; any other ESC pair is dropped.
            .esc => {
                self.escape = if (byte == '[') .csi else .none;
                continue;
            },
            // A CSI sequence ends with a byte in 0x40..0x7e ('m' for colors).
            .csi => {
                if (byte >= 0x40 and byte <= 0x7e) self.escape = .none;
                continue;
            },
        }
        if (byte == '\n') {
            self.handleLine(self.pending[0..self.pending_len]);
            self.pending_len = 0;
            self.pending_overflow = false;
        } else if (self.pending_len < self.pending.len) {
            self.pending[self.pending_len] = byte;
            self.pending_len += 1;
        } else self.pending_overflow = true;
    }
}

fn handleLine(self: *ExportJob, raw: []const u8) void {
    const line = std.mem.trimEnd(u8, raw, "\r");
    if (line.len == 0) return;
    @memcpy(self.tail[self.tail_next][0..line.len], line);
    self.tail_lens[self.tail_next] = line.len;
    self.tail_next = (self.tail_next + 1) % tail_lines;
    self.tail_count = @min(self.tail_count + 1, tail_lines);

    if (std.mem.startsWith(u8, line, "error: ")) {
        const room = self.errors.len - self.errors_len;
        const text = line["error: ".len..];
        const needed = text.len + @intFromBool(self.errors_len > 0);
        if (needed <= room) {
            if (self.errors_len > 0) {
                self.errors[self.errors_len] = '\n';
                self.errors_len += 1;
            }
            @memcpy(self.errors[self.errors_len..][0..text.len], text);
            self.errors_len += text.len;
        }
        return;
    }
    const message = stripLevel(line);
    if (parseProgress(message)) |progress| {
        self.progress = progress;
        @memcpy(self.progress_text[0..message.len], message);
        self.progress_text_len = message.len;
    } else if (parseDone(message)) |frames| self.done_frames = frames;
}

fn stripLevel(line: []const u8) []const u8 {
    inline for (.{ "info: ", "warning: ", "debug: " }) |prefix| {
        if (std.mem.startsWith(u8, line, prefix)) return line[prefix.len..];
    }
    return line;
}

/// `export: F/E frames (P%), ...` (from `range.formatProgress`).
pub fn parseProgress(message: []const u8) ?Progress {
    const prefix = "export: ";
    if (!std.mem.startsWith(u8, message, prefix)) return null;
    var rest = message[prefix.len..];
    const slash = std.mem.findScalar(u8, rest, '/') orelse return null;
    const frames = std.fmt.parseInt(u64, rest[0..slash], 10) catch return null;
    rest = rest[slash + 1 ..];
    const space = std.mem.find(u8, rest, " frames (") orelse return null;
    const expected = std.fmt.parseInt(u64, rest[0..space], 10) catch return null;
    rest = rest[space + " frames (".len ..];
    const percent_end = std.mem.find(u8, rest, "%)") orelse return null;
    const percent = std.fmt.parseInt(u8, rest[0..percent_end], 10) catch return null;
    return .{ .frames = frames, .expected = expected, .percent = @min(percent, 100) };
}

/// `export: done, N frames ...` -> N.
pub fn parseDone(message: []const u8) ?u64 {
    const prefix = "export: done, ";
    if (!std.mem.startsWith(u8, message, prefix)) return null;
    const rest = message[prefix.len..];
    const end = std.mem.find(u8, rest, " frames") orelse return null;
    return std.fmt.parseInt(u64, rest[0..end], 10) catch null;
}

fn finish(self: *ExportJob, io: std.Io) void {
    var child = self.child.?;
    self.child = null;
    // Already exited: wait only reaps and closes the pipe.
    const term = child.wait(io) catch |err| {
        self.fail("Lost track of the export process: {s}", .{@errorName(err)});
        return;
    };
    if (self.pending_len > 0) {
        self.handleLine(self.pending[0..self.pending_len]);
        self.pending_len = 0;
    }
    self.settle(io, term);
}

fn settle(self: *ExportJob, io: std.Io, term: std.process.Child.Term) void {
    const output = self.outputSlice();
    switch (term) {
        .exited => |code| switch (code) {
            0 => {
                self.state = .succeeded;
                if (self.done_frames) |frames| {
                    self.setSummary("Exported {d} frames to {s}", .{ frames, output });
                } else self.setSummary("Exported to {s}", .{output});
            },
            130 => {
                self.state = .cancelled;
                const kept = if (std.Io.Dir.cwd().statFile(io, output, .{})) |_| true else |_| false;
                const who = if (self.cancel_requested) "Cancelled" else "Interrupted";
                if (kept) {
                    self.setSummary("{s}, partial output kept: {s}", .{ who, output });
                } else self.setSummary("{s} before any output was written", .{who});
            },
            else => self.fail("Export failed (exit code {d})", .{code}),
        },
        .signal => |sig| self.fail("Export was killed by signal {d}", .{@backingInt(sig)}),
        else => self.fail("Export stopped abnormally", .{}),
    }
}

/// On GUI exit: SIGINT, then up to `timeout_ms` for a clean stop (ffmpeg
/// finalizes the partial file), then SIGKILL, so no orphan keeps writing.
pub fn shutdown(self: *ExportJob, io: std.Io, timeout_ms: u32) void {
    if (self.child == null) return;
    self.cancel();
    var waited: u32 = 0;
    while (waited < timeout_ms) : (waited += 20) {
        self.poll(io);
        if (self.child == null) return;
        io.sleep(.fromMilliseconds(20), .awake) catch {};
    }
    var child = self.child.?;
    self.child = null;
    if (child.id) |pid| std.posix.kill(pid, .KILL) catch {};
    _ = child.wait(io) catch {};
    self.state = .failed;
}

/// A set of taken paths for `outputPath` tests.
const Taken = struct {
    paths: []const []const u8,
    fn exists(self: Taken, path: []const u8) bool {
        for (self.paths) |p| if (std.mem.eql(u8, p, path)) return true;
        return false;
    }
};

const AllTaken = struct {
    fn exists(_: AllTaken, _: []const u8) bool {
        return true;
    }
};

test "output is the first free ULog-stem name beside the video, never the video itself" {
    var buffer: [256]u8 = undefined;
    const none: Taken = .{ .paths = &.{} };
    try std.testing.expectEqualStrings("data/log_14_2026-4-27-15-30-16.mp4", try outputPath(&buffer, "data/PXL_20260427_132735069__log_14_2026-4-27-15-30-16__off+18.000s.mp4", "logs/log_14_2026-4-27-15-30-16.ulg", none));
    try std.testing.expectEqualStrings("/v/flight.mp4", try outputPath(&buffer, "/v/a.MOV", "flight.ulg", none));
    try std.testing.expectEqualStrings("flight.mp4", try outputPath(&buffer, "a.mp4", "/x/flight.ulg", none));
    // Base taken -> -2; -2 taken too -> -3.
    try std.testing.expectEqualStrings("/v/flight-2.mp4", try outputPath(&buffer, "/v/a.mp4", "flight.ulg", Taken{ .paths = &.{"/v/flight.mp4"} }));
    try std.testing.expectEqualStrings("/v/flight-3.mp4", try outputPath(&buffer, "/v/a.mp4", "flight.ulg", Taken{ .paths = &.{ "/v/flight.mp4", "/v/flight-2.mp4" } }));
    // The source video named <stem>.mp4 is skipped even if `taken` misses it.
    try std.testing.expectEqualStrings("/v/flight-2.mp4", try outputPath(&buffer, "/v/flight.mp4", "/logs/flight.ulg", none));
    try std.testing.expectEqualStrings("flight-3.mp4", try outputPath(&buffer, "flight-2.mp4", "flight.ulg", Taken{ .paths = &.{"flight.mp4"} }));
    try std.testing.expectError(error.NoFreeName, outputPath(&buffer, "/v/a.mp4", "flight.ulg", AllTaken{}));
    try std.testing.expectError(error.InvalidUlogName, outputPath(&buffer, "a.mp4", "", none));
    var small: [8]u8 = undefined;
    try std.testing.expectError(error.NameTooLong, outputPath(&small, "/videos/a.mp4", "flight.ulg", none));
}

test "argv passes the output, log, exact offset and video" {
    var b: ArgvBuffers = .{};
    const argv = try buildArgv(&b, "/bin/ulog_syncer", "-out.mp4", .{ .video = "-v.mp4", .ulog = "--log.ulg", .offset_seconds = -18.0004 });
    const expected = [_][]const u8{ "/bin/ulog_syncer", "--export", "./-out.mp4", "--ulog", "./--log.ulg", "--offset", "-18.000400", "--", "-v.mp4" };
    try std.testing.expectEqual(expected.len, argv.len);
    for (expected, argv) |e, a| try std.testing.expectEqualStrings(e, a);
}

test "stderr lines: ANSI colors (CLICOLOR_FORCE) are dropped, also across reads" {
    var job: ExportJob = .{};
    job.feed("\x1b[32m\x1b[1minfo\x1b[0m\x1b[2m\x1b[1m: \x1b[0mexport: 110/4695 frames (2%), video 3.66 s, 54.8 fps, ETA 0:01:24\n\x1b[31m\x1b");
    try std.testing.expectEqual(Progress{ .frames = 110, .expected = 4695, .percent = 2 }, job.progress.?);
    try std.testing.expectEqualStrings("info: export: 110/4695 frames (2%), video 3.66 s, 54.8 fps, ETA 0:01:24", job.tailLine(0));
    job.feed("[1merror\x1b[0m: ffmpeg not found on PATH\n");
    try std.testing.expectEqualStrings("ffmpeg not found on PATH", job.errorText());
}

test "stderr lines: progress, errors, done and a bounded tail" {
    var job: ExportJob = .{};
    job.feed("info: export: 12/4695 frames (0%), video 0.40 s, 3.1 fps, ETA 0:24:52\nerror: output");
    try std.testing.expectEqual(Progress{ .frames = 12, .expected = 4695, .percent = 0 }, job.progress.?);
    try std.testing.expectEqualStrings("export: 12/4695 frames (0%), video 0.40 s, 3.1 fps, ETA 0:24:52", job.progressText());
    try std.testing.expectEqualStrings("", job.errorText());
    job.feed(" already exists\r\nerror: ExportOutputExists\n\ninfo: export: done, 149 frames (30.004-34.971 s) in 50.0 s (3.0 fps); ffmpeg exit 0\n");
    try std.testing.expectEqualStrings("output already exists\nExportOutputExists", job.errorText());
    try std.testing.expectEqual(@as(?u64, 149), job.done_frames);
    try std.testing.expectEqual(@as(usize, 4), job.tail_count);
    try std.testing.expectEqualStrings("error: output already exists", job.tailLine(1));
    for (0..30) |i| {
        var line: [32]u8 = undefined;
        job.feed(try std.mem.print(&line, "line {d}\n", .{i}));
    }
    try std.testing.expectEqual(@as(usize, tail_lines), job.tail_count);
    try std.testing.expectEqualStrings("line 10", job.tailLine(0));
    try std.testing.expectEqualStrings("line 29", job.tailLine(tail_lines - 1));
}

test "progress and done parsers reject other lines" {
    try std.testing.expect(parseProgress("export: done, 149 frames") == null);
    try std.testing.expect(parseProgress("export: a/b frames (1%)") == null);
    try std.testing.expect(parseProgress("ffmpeg version 8") == null);
    try std.testing.expect(parseDone("export: 1/2 frames (50%)") == null);
    try std.testing.expectEqual(@as(?u64, 4695), parseDone("export: done, 4695 frames (0.0-157.5 s)"));
}

fn runToEnd(job: *ExportJob, io: std.Io) !void {
    var waited: u32 = 0;
    while (job.running()) : (waited += 1) {
        if (waited > 500) return error.Timeout;
        job.poll(io);
        try io.sleep(.fromMilliseconds(10), .awake);
    }
}

/// A stand-in for the executable: a shell script that ignores the export
/// arguments, writes the given stderr and exits with the given code.
fn fakeExe(dir: std.testing.TmpDir, buffer: []u8, name: []const u8, script: []const u8) ![]const u8 {
    try dir.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = script, .flags = .{ .permissions = .executable_file } });
    const end = try dir.dir.realPathFile(std.testing.io, ".", buffer);
    buffer[end] = '/';
    @memcpy(buffer[end + 1 ..][0..name.len], name);
    return buffer[0 .. end + 1 + name.len];
}

test "a child run: success, failure with error lines, a numbered name when taken" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buffer: [path_capacity]u8 = undefined;
    const dir = dir_buffer[0..try tmp.dir.realPathFile(io, ".", &dir_buffer)];
    var video_buffer: [path_capacity]u8 = undefined;
    const video = try std.mem.print(&video_buffer, "{s}/v.mp4", .{dir});
    var job: ExportJob = .{};

    var exe_buffer: [path_capacity]u8 = undefined;
    const ok = try fakeExe(tmp, &exe_buffer, "ok.sh", "#!/bin/sh\necho 'info: export: 1/2 frames (50%), video 0.03 s, 1.0 fps, ETA 0:00:01' >&2\necho 'info: export: done, 2 frames (0.000-0.033 s)' >&2\nexit 0\n");
    try std.testing.expect(job.startWith(io, ok, .{ .video = video, .ulog = "/l/flight.ulg", .offset_seconds = 1 }));
    try runToEnd(&job, io);
    try std.testing.expectEqual(State.succeeded, job.state);
    try std.testing.expectEqual(@as(u64, 1), job.progress.?.frames);
    try std.testing.expect(std.mem.startsWith(u8, job.summaryText(), "Exported 2 frames to "));
    try std.testing.expect(std.mem.endsWith(u8, job.summaryText(), "/flight.mp4"));

    var bad_buffer: [path_capacity]u8 = undefined;
    const bad = try fakeExe(tmp, &bad_buffer, "bad.sh", "#!/bin/sh\necho 'error: ffmpeg not found on PATH' >&2\nexit 1\n");
    try std.testing.expect(job.startWith(io, bad, .{ .video = video, .ulog = "/l/flight.ulg", .offset_seconds = 1 }));
    try runToEnd(&job, io);
    try std.testing.expectEqual(State.failed, job.state);
    try std.testing.expectEqualStrings("Export failed (exit code 1)", job.summaryText());
    try std.testing.expectEqualStrings("ffmpeg not found on PATH", job.errorText());

    try tmp.dir.writeFile(io, .{ .sub_path = "flight.mp4", .data = "" });
    try std.testing.expect(job.startWith(io, ok, .{ .video = video, .ulog = "/l/flight.ulg", .offset_seconds = 1 }));
    try std.testing.expect(std.mem.endsWith(u8, job.outputSlice(), "/flight-2.mp4"));
    try runToEnd(&job, io);
    job.dismiss();
    try std.testing.expectEqual(State.idle, job.state);
}

test "cancel sends SIGINT; exit 130 reports the kept partial output" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buffer: [path_capacity]u8 = undefined;
    const dir = dir_buffer[0..try tmp.dir.realPathFile(io, ".", &dir_buffer)];
    var video_buffer: [path_capacity]u8 = undefined;
    const video = try std.mem.print(&video_buffer, "{s}/v.mp4", .{dir});
    // $2 is the output path; the script writes it and exits 130 on SIGINT.
    var exe_buffer: [path_capacity]u8 = undefined;
    const exe = try fakeExe(tmp, &exe_buffer, "slow.sh", "#!/bin/sh\ntrap 'echo partial > \"$2\"; exit 130' INT\necho 'info: started' >&2\nwhile :; do sleep 0.05; done\n");
    var job: ExportJob = .{};
    try std.testing.expect(job.startWith(io, exe, .{ .video = video, .ulog = "flight.ulg", .offset_seconds = 0 }));
    // Let the shell install its trap before the signal.
    var waited: u32 = 0;
    while (job.tail_count == 0 and waited < 500) : (waited += 1) {
        job.poll(io);
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    job.cancel();
    try runToEnd(&job, io);
    try std.testing.expectEqual(State.cancelled, job.state);
    try std.testing.expect(std.mem.startsWith(u8, job.summaryText(), "Cancelled, partial output kept: "));
}
