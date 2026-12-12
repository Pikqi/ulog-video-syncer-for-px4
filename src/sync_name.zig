//! Encodes a found synchronization (ULog file and telemetry offset) into a
//! video file name and parses it back. Pure: no file system access.
//!
//! Format: `<video stem>__<ulog stem>__off<+|-><seconds>.<3 digits>s<ext>`,
//! for example `PXL_1__log_14_2026-4-27-15-30-16__off+12.345s.mp4`.
//! The offset is stored in whole milliseconds. A ULog stem must be nonempty,
//! must not contain `__` and must not start or end with `_`, so the last `__`
//! before `__off` always separates the two stems unambiguously; the video stem
//! may contain anything.
const std = @import("std");

const marker = "__off";
const separator = "__";
/// Integer seconds digits accepted when parsing; bounds the millisecond value.
const max_integer_digits = 9;
pub const max_offset_seconds: f64 = 999_999_999;

pub const Parsed = struct {
    /// The original video stem, without the sync suffix or extension.
    video_stem: []const u8,
    ulog_stem: []const u8,
    offset_ms: i64,
    /// The extension including its dot, or empty.
    extension: []const u8,

    pub fn offsetSeconds(self: Parsed) f64 {
        return @as(f64, @floatFromInt(self.offset_ms)) / 1000;
    }
};

pub const EncodeError = error{ InvalidUlogStem, InvalidOffset, NoSpaceLeft };

/// Parses a file name (a basename or a path; only the basename is used).
/// Returns null for names without a well-formed suffix.
pub fn parse(name: []const u8) ?Parsed {
    const base = std.Io.Dir.path.basename(name);
    // Without an extension, ".ddds" of the offset looks like one.
    return parseStem(base, std.Io.Dir.path.extension(base)) orelse parseStem(base, "");
}

fn parseStem(base: []const u8, extension: []const u8) ?Parsed {
    const stem = base[0 .. base.len - extension.len];
    const off = std.mem.findLast(u8, stem, marker) orelse return null;
    const offset_ms = parseOffset(stem[off + marker.len ..]) orelse return null;
    const head = stem[0..off];
    const split = std.mem.findLast(u8, head, separator) orelse return null;
    const ulog_stem = head[split + separator.len ..];
    const video_stem = head[0..split];
    if (video_stem.len == 0 or !validUlogStem(ulog_stem)) return null;
    return .{ .video_stem = video_stem, .ulog_stem = ulog_stem, .offset_ms = offset_ms, .extension = extension };
}

/// `<+|->digits.ddds`, exactly three decimals.
fn parseOffset(text: []const u8) ?i64 {
    if (text.len < "+0.000s".len) return null;
    const negative = switch (text[0]) {
        '+' => false,
        '-' => true,
        else => return null,
    };
    if (text[text.len - 1] != 's') return null;
    const number = text[1 .. text.len - 1];
    const dot = std.mem.findScalar(u8, number, '.') orelse return null;
    const integer = number[0..dot];
    const fraction = number[dot + 1 ..];
    if (integer.len == 0 or integer.len > max_integer_digits or fraction.len != 3) return null;
    var ms: i64 = 0;
    for (integer) |digit| {
        if (!std.ascii.isDigit(digit)) return null;
        ms = ms * 10 + (digit - '0');
    }
    for (fraction) |digit| {
        if (!std.ascii.isDigit(digit)) return null;
        ms = ms * 10 + (digit - '0');
    }
    return if (negative) -ms else ms;
}

pub fn validUlogStem(stem: []const u8) bool {
    return stem.len > 0 and stem[0] != '_' and stem[stem.len - 1] != '_' and
        std.mem.find(u8, stem, separator) == null and std.mem.findScalar(u8, stem, '/') == null;
}

/// The ULog file name without its extension, as encoded in video names.
pub fn ulogStem(path: []const u8) []const u8 {
    const base = std.Io.Dir.path.basename(path);
    return base[0 .. base.len - std.Io.Dir.path.extension(base).len];
}

/// Rounds an offset to the encoded millisecond resolution.
pub fn offsetMilliseconds(offset_seconds: f64) EncodeError!i64 {
    if (!std.math.isFinite(offset_seconds) or @abs(offset_seconds) > max_offset_seconds) return error.InvalidOffset;
    return @intFromFloat(@round(offset_seconds * 1000));
}

/// Writes the new basename for `video_name` (basename or path) into `buffer`.
/// An existing well-formed suffix is replaced rather than appended to.
pub fn encode(buffer: []u8, video_name: []const u8, ulog_stem: []const u8, offset_seconds: f64) EncodeError![]const u8 {
    if (!validUlogStem(ulog_stem)) return error.InvalidUlogStem;
    const ms = try offsetMilliseconds(offset_seconds);
    const base = std.Io.Dir.path.basename(video_name);
    const old = parse(base);
    const extension = if (old) |o| o.extension else std.Io.Dir.path.extension(base);
    const video_stem = if (old) |o| o.video_stem else base[0 .. base.len - extension.len];
    const magnitude = @abs(ms);
    return std.mem.print(buffer, "{s}" ++ separator ++ "{s}" ++ marker ++ "{c}{d}.{d:0>3}s{s}", .{
        video_stem, ulog_stem, @as(u8, if (ms < 0) '-' else '+'), magnitude / 1000, magnitude % 1000, extension,
    });
}

const testing = std.testing;

test "encode and parse round-trip" {
    var buffer: [256]u8 = undefined;
    const name = try encode(&buffer, "dir/PXL_20260427_132735069.mp4", "log_14_2026-4-27-15-30-16", 12.345);
    try testing.expectEqualStrings("PXL_20260427_132735069__log_14_2026-4-27-15-30-16__off+12.345s.mp4", name);
    const parsed = parse(name).?;
    try testing.expectEqualStrings("PXL_20260427_132735069", parsed.video_stem);
    try testing.expectEqualStrings("log_14_2026-4-27-15-30-16", parsed.ulog_stem);
    try testing.expectEqualStrings(".mp4", parsed.extension);
    try testing.expectEqual(@as(i64, 12_345), parsed.offset_ms);
    try testing.expectEqual(@as(f64, 12.345), parsed.offsetSeconds());
    try testing.expectEqual(@as(i64, 12_345), parse("/videos/x/" ++ "PXL_20260427_132735069__log_14_2026-4-27-15-30-16__off+12.345s.mp4").?.offset_ms);
}

test "negative, zero and rounded offsets" {
    var buffer: [256]u8 = undefined;
    try testing.expectEqualStrings("v__log__off-0.250s.mov", try encode(&buffer, "v.mov", "log", -0.25));
    try testing.expectEqual(@as(i64, -250), parse("v__log__off-0.250s.mov").?.offset_ms);
    try testing.expectEqualStrings("v__log__off-61.000s.mov", try encode(&buffer, "v.mov", "log", -61));
    try testing.expectEqual(@as(f64, -61), parse("v__log__off-61.000s.mov").?.offsetSeconds());
    // Values that round to zero never produce "-0.000".
    try testing.expectEqualStrings("v__log__off+0.000s.mov", try encode(&buffer, "v.mov", "log", -0.0004));
    try testing.expectEqualStrings("v__log__off+1.235s.mov", try encode(&buffer, "v.mov", "log", 1.2346));
    try testing.expectError(error.InvalidOffset, encode(&buffer, "v.mov", "log", std.math.nan(f64)));
    try testing.expectError(error.InvalidOffset, encode(&buffer, "v.mov", "log", std.math.inf(f64)));
    try testing.expectError(error.InvalidOffset, encode(&buffer, "v.mov", "log", 1e12));
}

test "re-encoding replaces an existing suffix" {
    var buffer: [256]u8 = undefined;
    var again: [256]u8 = undefined;
    const first = try encode(&buffer, "clip.mp4", "log_1", 3);
    const second = try encode(&again, first, "log_2", -4.5);
    try testing.expectEqualStrings("clip__log_2__off-4.500s.mp4", second);
    // Video stems may contain double underscores themselves.
    const odd = try encode(&buffer, "a__b___c.mkv", "log", 1);
    try testing.expectEqualStrings("a__b___c__log__off+1.000s.mkv", odd);
    try testing.expectEqualStrings("a__b___c", parse(odd).?.video_stem);
    try testing.expectEqualStrings("a__b___c__log__off+2.000s.mkv", try encode(&again, odd, "log", 2));
}

test "names without a suffix and extensionless names" {
    try testing.expect(parse("PXL_20260427_132735069.mp4") == null);
    try testing.expect(parse("plain") == null);
    try testing.expect(parse("") == null);
    var buffer: [64]u8 = undefined;
    const name = try encode(&buffer, "noext", "log", 1);
    try testing.expectEqualStrings("noext__log__off+1.000s", name);
    try testing.expectEqualStrings("", parse(name).?.extension);
    var again: [64]u8 = undefined;
    try testing.expectEqualStrings("noext__log__off-2.000s", try encode(&again, name, "log", -2));
}

test "malformed suffixes are not parsed" {
    inline for (.{
        "v__log__off12.345s.mp4", // no sign
        "v__log__off+12.34s.mp4", // two decimals
        "v__log__off+12.3456s.mp4", // four decimals
        "v__log__off+12s.mp4", // no fraction
        "v__log__off+.345s.mp4", // no integer digits
        "v__log__off+12.345.mp4", // no unit
        "v__log__off+1x.345s.mp4",
        "v__log__off+12.345sx.mp4",
        "v__log__off+1234567890.000s.mp4", // too many digits
        "v__off+1.000s.mp4", // no ULog stem
        "__log__off+1.000s.mp4", // empty video stem
        "v____off+1.000s.mp4", // empty ULog stem
        "v__log___off+1.000s.mp4", // ULog stem cannot end with '_'
    }) |name| {
        if (parse(name)) |parsed| {
            std.debug.print("unexpected parse of {s}: {s} / {s}\n", .{ name, parsed.video_stem, parsed.ulog_stem });
            return error.TestUnexpectedParse;
        }
    }
    var buffer: [64]u8 = undefined;
    try testing.expectError(error.InvalidUlogStem, encode(&buffer, "v.mp4", "", 1));
    try testing.expectError(error.InvalidUlogStem, encode(&buffer, "v.mp4", "a__b", 1));
    try testing.expectError(error.InvalidUlogStem, encode(&buffer, "v.mp4", "_a", 1));
    try testing.expectError(error.InvalidUlogStem, encode(&buffer, "v.mp4", "a_", 1));
    var tiny: [8]u8 = undefined;
    try testing.expectError(error.NoSpaceLeft, encode(&tiny, "video.mp4", "log", 1));
}

test "ulog stems come from basenames" {
    try testing.expectEqualStrings("log_14", ulogStem("/data/log_14.ulg"));
    try testing.expectEqualStrings("flight", ulogStem("flight.ULG"));
}
