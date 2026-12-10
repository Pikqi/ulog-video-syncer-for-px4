//! The ffmpeg subprocess: raw RGBA frames on stdin, the source's audio copied,
//! H.264 BT.709 tv-range out. Pure (no C imports): argv building is unit-tested.
const std = @import("std");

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
/// protocol.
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
    try argv.appendSlice(arena, &.{
        "-i",               try std.fmt.allocPrint(arena, "file:{s}", .{o.source_path}),
        "-map",             "0:v:0",
        "-map",             "1:a?",
        "-vf",              "vflip,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p",
        "-c:v",             "libx264",
        "-preset",          o.preset,
        "-crf",             try std.fmt.allocPrint(arena, "{d}", .{o.crf}),
        "-pix_fmt",         "yuv420p",
        "-colorspace",      "bt709",
        "-color_primaries", "bt709",
        "-color_trc",       "bt709",
        "-color_range",     "tv",
        "-c:a",             "copy",
        "-shortest",        "-movflags",
        "+faststart",       try std.fmt.allocPrint(arena, "file:{s}", .{o.output_path}),
    });
    return argv.items;
}

test "argv matches the reference command" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const argv = try buildArgv(arena_state.allocator(), .{
        .width = 1920,
        .height = 1080,
        .fps = 29.79604,
        .source_path = "/v/a.mp4",
        .audio_start_s = 30.004189,
        .audio_duration_s = 4.995811,
        .output_path = "/o/out.mp4",
    });
    const expected = [_][]const u8{
        "ffmpeg",       "-hide_banner",    "-loglevel",        "warning",                                                        "-nostats",    "-n",
        "-f",           "rawvideo",        "-pix_fmt",         "rgba",                                                           "-video_size", "1920x1080",
        "-framerate",   "29.796040",       "-i",               "pipe:0",                                                         "-ss",         "30.004189",
        "-t",           "4.995811",        "-i",               "file:/v/a.mp4",                                                  "-map",        "0:v:0",
        "-map",         "1:a?",            "-vf",              "vflip,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p", "-c:v",        "libx264",
        "-preset",      "medium",          "-crf",             "18",                                                             "-pix_fmt",    "yuv420p",
        "-colorspace",  "bt709",           "-color_primaries", "bt709",                                                          "-color_trc",  "bt709",
        "-color_range", "tv",              "-c:a",             "copy",                                                           "-shortest",   "-movflags",
        "+faststart",   "file:/o/out.mp4",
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
        }
        try std.testing.expectEqualStrings("file:-odd:name.mp4", argv[17]);
        try std.testing.expectEqualStrings("30.000000", argv[13]);
        try std.testing.expectEqualStrings("640x360", argv[11]);
        try std.testing.expectEqualStrings("file:out:x.mp4", argv[argv.len - 1]);
    }
}
