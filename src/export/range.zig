//! Pure export arithmetic: the [from, to) range in video time, output size and
//! frame rate, the audio window handed to ffmpeg and progress text.
const std = @import("std");

/// [from, to) in video time (mpv `time-pos`), seconds.
pub const Range = struct { from: f64, to: f64 };
/// mpv's hr-seek keeps frames with pts >= target - 0.005 s.
pub const hr_seek_tolerance: f64 = 0.005;
pub const max_dimension: i64 = 8192;

/// `from` defaults to 0 and `to` to the video duration; a later `to` is clamped
/// to the duration. A start at or past the end is an empty range.
pub fn resolve(from: ?f64, to: ?f64, duration: f64) error{ExportRangeEmpty}!Range {
    const start = from orelse 0;
    const end = @min(to orelse duration, duration);
    if (start >= duration or end <= start) return error.ExportRangeEmpty;
    return .{ .from = start, .to = end };
}

/// The end is exclusive: a frame with pts >= to is not exported.
pub fn includes(r: Range, pts: f64) bool {
    return pts < r.to;
}

/// Estimate for progress only (sources may be variable frame rate).
pub fn expectedFrames(r: Range, fps: f64) u64 {
    const frames = @round((r.to - r.from) * fps);
    return if (frames > 0 and std.math.isFinite(frames)) @intFromFloat(frames) else 0;
}

/// ffmpeg input `-ss`/`-t` for the source's audio, aligned with the first
/// exported frame rather than the requested `from`.
pub const AudioWindow = struct { start: ?f64, duration: ?f64 };

/// Extra audio past `to`: ffmpeg's -shortest drops video frames when the audio
/// ends first (the last frame lasts past `to`), and cuts the surplus audio at
/// the video's end itself.
pub const audio_tail_s: f64 = 1;

pub fn audioWindow(first_pts: f64, r: Range, to_given: bool) AudioWindow {
    return .{
        .start = if (first_pts < 1e-3) null else first_pts,
        .duration = if (to_given) r.to - @max(first_pts, 0) + audio_tail_s else null,
    };
}

pub const Size = struct { width: u32, height: u32 };

/// Output size from mpv's `video-out-params` display size (pixel aspect and
/// crop applied, rotation not): swapped for 90/270 degrees, rounded down to
/// even numbers for yuv420p.
pub fn outputSize(dw: i64, dh: i64, rotate: i64, max_renderbuffer: i64) error{ VideoLoadFailed, OutputTooLarge }!Size {
    if (dw <= 1 or dh <= 1) return error.VideoLoadFailed;
    const quarter = @mod(rotate, 180) == 90;
    const w = (if (quarter) dh else dw) & ~@as(i64, 1);
    const h = (if (quarter) dw else dh) & ~@as(i64, 1);
    const limit = @min(max_renderbuffer, max_dimension);
    if (w > limit or h > limit) return error.OutputTooLarge;
    return .{ .width = @intCast(w), .height = @intCast(h) };
}

fn plausibleFps(fps: ?f64) ?f64 {
    const value = fps orelse return null;
    return if (std.math.isFinite(value) and value >= 1 and value <= 240) value else null;
}

/// The source's average frame rate (mpv `container-fps`, ffprobe
/// `avg_frame_rate`), else mpv's estimate, else 30.
pub fn chooseFps(container_fps: ?f64, estimated_vf_fps: ?f64) f64 {
    return plausibleFps(container_fps) orelse plausibleFps(estimated_vf_fps) orelse 30;
}

/// `h:mm:ss`.
pub fn formatDuration(buf: []u8, seconds: f64) []const u8 {
    const total: u64 = if (seconds > 0 and std.math.isFinite(seconds)) @intFromFloat(@round(seconds)) else 0;
    return std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}", .{ total / 3600, total / 60 % 60, total % 60 }) catch buf[0..0];
}

/// One progress line. The percentage stops at 99 until the export finishes
/// (the expected count is an estimate).
pub fn formatProgress(buf: []u8, frames: u64, expected: u64, pts: f64, fps_wall: f64, eta_s: ?f64) []const u8 {
    const percent: u64 = if (expected == 0) 0 else @min(99, frames * 100 / expected);
    var eta_buf: [32]u8 = undefined;
    const eta = if (eta_s) |s| formatDuration(&eta_buf, s) else "?";
    return std.fmt.bufPrint(buf, "export: {d}/{d} frames ({d}%), video {d:.2} s, {d:.1} fps, ETA {s}", .{ frames, expected, percent, pts, fps_wall, eta }) catch buf[0..0];
}

test "range defaults, clamps the end and rejects an empty range" {
    try std.testing.expectEqual(Range{ .from = 0, .to = 157.5 }, try resolve(null, null, 157.5));
    try std.testing.expectEqual(Range{ .from = 30, .to = 35 }, try resolve(30, 35, 157.5));
    try std.testing.expectEqual(Range{ .from = 150, .to = 157.5 }, try resolve(150, 200, 157.5));
    try std.testing.expectError(error.ExportRangeEmpty, resolve(157.5, null, 157.5));
    try std.testing.expectError(error.ExportRangeEmpty, resolve(200, null, 157.5));
}

test "the end is exclusive and frame estimates round" {
    const r: Range = .{ .from = 30, .to = 35 };
    try std.testing.expect(includes(r, 34.999));
    try std.testing.expect(!includes(r, 35));
    try std.testing.expectEqual(@as(u64, 149), expectedFrames(r, 29.796));
}

test "audio window follows the first frame" {
    const r: Range = .{ .from = 30, .to = 35 };
    const w = audioWindow(30.004189, r, true);
    try std.testing.expectEqual(@as(f64, 30.004189), w.start.?);
    try std.testing.expectApproxEqAbs(@as(f64, 5.995811), w.duration.?, 1e-9);
    const whole = audioWindow(0.0005, .{ .from = 0, .to = 157 }, false);
    try std.testing.expect(whole.start == null and whole.duration == null);
}

test "output size is even, rotation swaps and limits apply" {
    try std.testing.expectEqual(Size{ .width = 1920, .height = 1080 }, try outputSize(1920, 1080, 0, 16384));
    try std.testing.expectEqual(Size{ .width = 1918, .height = 1078 }, try outputSize(1919, 1079, 0, 16384));
    try std.testing.expectEqual(Size{ .width = 1080, .height = 1920 }, try outputSize(1920, 1080, 90, 16384));
    try std.testing.expectEqual(Size{ .width = 1080, .height = 1920 }, try outputSize(1920, 1080, 270, 16384));
    try std.testing.expectEqual(Size{ .width = 1920, .height = 1080 }, try outputSize(1920, 1080, 180, 16384));
    try std.testing.expectError(error.OutputTooLarge, outputSize(8194, 1080, 0, 16384));
    try std.testing.expectError(error.OutputTooLarge, outputSize(4096, 1080, 0, 4000));
    try std.testing.expectError(error.VideoLoadFailed, outputSize(1, 1080, 0, 16384));
}

test "fps prefers the container average" {
    try std.testing.expectEqual(@as(f64, 29.796), chooseFps(29.796, 30));
    try std.testing.expectEqual(@as(f64, 29.9), chooseFps(0, 29.9));
    try std.testing.expectEqual(@as(f64, 29.9), chooseFps(null, 29.9));
    try std.testing.expectEqual(@as(f64, 30), chooseFps(null, std.math.nan(f64)));
    try std.testing.expectEqual(@as(f64, 30), chooseFps(1000, 0));
}

test "progress text and ETA" {
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("export: 1234/4695 frames (26%), video 41.37 s, 3.1 fps, ETA 0:24:52", formatProgress(&buf, 1234, 4695, 41.37, 3.1, 1492));
    try std.testing.expectEqualStrings("export: 150/149 frames (99%), video 34.97 s, 2.8 fps, ETA ?", formatProgress(&buf, 150, 149, 34.971356, 2.8, null));
    try std.testing.expectEqualStrings("1:02:05", formatDuration(&buf, 3725.04));
}
