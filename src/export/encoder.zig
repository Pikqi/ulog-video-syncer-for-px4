//! The ffmpeg subprocess: raw RGBA frames on stdin, the source's audio copied,
//! H.264 BT.709 tv-range out. Pure (no C imports): argv building is unit-tested.
const std = @import("std");

/// GL rows are bottom-up; RGB->YUV uses the BT.709 matrix in tv range.
const video_filter = "vflip,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv";

pub const Options = struct {
    ffmpeg: []const u8 = "ffmpeg",
    width: u32,
    height: u32,
    fps: f64,
    source_path: []const u8,
    /// PTS of the first emitted frame; null or 0 means no -ss.
    audio_start_s: ?f64,
    /// to - audio_start; null means to the end (no -t).
    audio_duration_s: ?f64,
    output_path: []const u8,
    crf: u8 = 18,
    preset: []const u8 = "medium",
};

/// Allocates every string in `arena`. Does not touch the file system. Paths
/// get a `file:` prefix so a leading `-` or a `:` cannot read as an option or
/// protocol. `setparams` tags the frames BT.709: ffmpeg 9 propagates the
/// raw input's unspecified primaries/transfer over the -color_* output
/// options otherwise. With an audio duration (--to) `-shortest` ends the
/// output with the video, also after Ctrl-C; the caller makes that window
/// longer than the video, since -shortest drops video frames when the audio
/// ends first. Without one (to the end) the source's own audio may end first,
/// so there is no -shortest and an interrupt stops ffmpeg with SIGINT instead
/// (Encoder.interrupt).
pub fn buildArgv(arena: std.mem.Allocator, o: Options) ![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{ o.ffmpeg, "-hide_banner", "-loglevel", "warning", "-nostats", "-n" });
    try argv.appendSlice(arena, &.{
        "-f",          "rawvideo",
        "-pix_fmt",    "rgba",
        "-video_size", try std.fmt.allocPrint(arena, "{d}x{d}", .{ o.width, o.height }),
        "-framerate",  try std.fmt.allocPrint(arena, "{d:.6}", .{o.fps}),
        "-i",          "pipe:0",
    });
    if (o.audio_start_s) |start| if (start > 0) try argv.appendSlice(arena, &.{ "-ss", try std.fmt.allocPrint(arena, "{d:.6}", .{start}) });
    if (o.audio_duration_s) |duration| try argv.appendSlice(arena, &.{ "-t", try std.fmt.allocPrint(arena, "{d:.6}", .{duration}) });
    try argv.appendSlice(arena, &.{ "-i", try std.fmt.allocPrint(arena, "file:{s}", .{o.source_path}) });
    try argv.appendSlice(arena, &.{
        "-map",             "0:v:0",
        "-map",             "1:a?",
        "-vf",              video_filter,
        "-c:v",             "libx264",
        "-preset",          o.preset,
        "-crf",             try std.fmt.allocPrint(arena, "{d}", .{o.crf}),
        "-pix_fmt",         "yuv420p",
        "-colorspace",      "bt709",
        "-color_primaries", "bt709",
        "-color_trc",       "bt709",
        "-color_range",     "tv",
        "-c:a",             "copy",
    });
    if (o.audio_duration_s != null) try argv.append(arena, "-shortest");
    try argv.appendSlice(arena, &.{ "-movflags", "+faststart" });
    try argv.append(arena, try std.fmt.allocPrint(arena, "file:{s}", .{o.output_path}));
    return argv.items;
}

pub const ProbeError = error{ FfmpegNotFound, FfmpegMissingLibx264 } || std.mem.Allocator.Error;

/// Checks that `ffmpeg` is on PATH and has libx264; logs its version line.
pub fn probe(io: std.Io, gpa: std.mem.Allocator) ProbeError!void {
    const encoders = std.process.run(gpa, io, .{ .argv = &.{ "ffmpeg", "-hide_banner", "-encoders" } }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.FfmpegNotFound,
    };
    defer gpa.free(encoders.stdout);
    defer gpa.free(encoders.stderr);
    if (std.mem.indexOf(u8, encoders.stdout, " libx264 ") == null) return error.FfmpegMissingLibx264;
    const version = std.process.run(gpa, io, .{ .argv = &.{ "ffmpeg", "-version" } }) catch return;
    defer gpa.free(version.stdout);
    defer gpa.free(version.stderr);
    const line = std.mem.sliceTo(version.stdout, '\n');
    if (line.len != 0) std.log.info("{s}", .{line});
}

/// A running ffmpeg reading raw frames from its stdin. It runs in its own
/// process group so a terminal Ctrl-C reaches only ulog_syncer, which then
/// closes the pipe and lets ffmpeg finalize the file.
pub const Encoder = struct {
    child: std.process.Child,
    io: std.Io,

    pub fn start(io: std.Io, argv: []const []const u8) error{EncoderStartFailed}!Encoder {
        const child = std.process.spawn(io, .{
            .argv = argv,
            .stdin = .pipe,
            .stdout = .ignore,
            .stderr = .inherit,
            .pgid = 0,
        }) catch |err| {
            std.log.err("could not start ffmpeg: {s}", .{@errorName(err)});
            return error.EncoderStartFailed;
        };
        return .{ .child = child, .io = io };
    }

    /// Blocks while ffmpeg is behind (pipe backpressure). BrokenPipe: ffmpeg
    /// exited; SIGPIPE must be ignored for this error to be returned.
    pub fn writeFrame(self: *Encoder, rgba: []const u8) error{ BrokenPipe, WriteFailed }!void {
        const stdin = self.child.stdin orelse return error.BrokenPipe;
        stdin.writeStreamingAll(self.io, rgba) catch |err| return switch (err) {
            error.BrokenPipe => error.BrokenPipe,
            else => error.WriteFailed,
        };
    }

    fn closeInput(self: *Encoder) void {
        if (self.child.stdin) |stdin| {
            stdin.close(self.io);
            self.child.stdin = null;
        }
    }

    /// Closes stdin (ffmpeg finalizes the file) and waits for it to exit.
    pub fn finish(self: *Encoder) !std.process.Child.Term {
        self.closeInput();
        return self.child.wait(self.io);
    }

    /// For an interrupted export without -shortest: closes stdin, then sends
    /// SIGINT so ffmpeg stops reading the source's audio near the last frame
    /// and finalizes the file (a frame still queued inside ffmpeg may be
    /// dropped). Closing stdin alone would copy the audio to the source's end.
    pub fn interrupt(self: *Encoder) !std.process.Child.Term {
        self.closeInput();
        if (self.child.id) |pid| std.posix.kill(pid, .INT) catch {};
        return self.child.wait(self.io);
    }

    /// Closes stdin, sends SIGTERM and waits.
    pub fn abort(self: *Encoder) void {
        self.closeInput();
        self.child.kill(self.io);
    }
};

test "argv matches the reference command" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const argv = try buildArgv(arena_state.allocator(), .{
        .width = 1920,
        .height = 1080,
        .fps = 29.79604,
        .source_path = "/v/a.mp4",
        .audio_start_s = 30.004189,
        .audio_duration_s = 5.995811,
        .output_path = "/o/out.mp4",
    });
    const expected = [_][]const u8{
        "ffmpeg",
        "-hide_banner",
        "-loglevel",
        "warning",
        "-nostats",
        "-n",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgba",
        "-video_size",
        "1920x1080",
        "-framerate",
        "29.796040",
        "-i",
        "pipe:0",
        "-ss",
        "30.004189",
        "-t",
        "5.995811",
        "-i",
        "file:/v/a.mp4",
        "-map",
        "0:v:0",
        "-map",
        "1:a?",
        "-vf",
        "vflip,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv",
        "-c:v",
        "libx264",
        "-preset",
        "medium",
        "-crf",
        "18",
        "-pix_fmt",
        "yuv420p",
        "-colorspace",
        "bt709",
        "-color_primaries",
        "bt709",
        "-color_trc",
        "bt709",
        "-color_range",
        "tv",
        "-c:a",
        "copy",
        "-shortest",
        "-movflags",
        "+faststart",
        "file:/o/out.mp4",
    };
    try std.testing.expectEqual(expected.len, argv.len);
    for (expected, argv) |e, a| try std.testing.expectEqualStrings(e, a);
}

test "argv omits -ss from zero and -t without an end; paths are protected" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]?f64{ null, 0 }) |start| {
        const argv = try buildArgv(arena, .{ .width = 640, .height = 360, .fps = 30, .source_path = "-odd:name.mp4", .audio_start_s = start, .audio_duration_s = null, .output_path = "out:x.mp4" });
        for (argv) |arg| {
            try std.testing.expect(!std.mem.eql(u8, arg, "-ss"));
            try std.testing.expect(!std.mem.eql(u8, arg, "-t"));
            try std.testing.expect(!std.mem.eql(u8, arg, "-shortest"));
        }
        try std.testing.expectEqualStrings("file:-odd:name.mp4", argv[17]);
        try std.testing.expectEqualStrings("30.000000", argv[13]);
        try std.testing.expectEqualStrings("640x360", argv[11]);
        try std.testing.expectEqualStrings("file:out:x.mp4", argv[argv.len - 1]);
    }
}
