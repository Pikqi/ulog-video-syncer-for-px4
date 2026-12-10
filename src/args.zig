const std = @import("std");
const sync_name = @import("sync_name.zig");

pub const Args = struct {
    smoke_test: bool = false,
    path: ?[]const u8 = null,
    ulog: ?[]const u8 = null,
    start_seconds: ?f64 = null,
    /// --export: write the video with the telemetry HUD here instead of opening the GUI.
    export_path: ?[]const u8 = null,
    /// --offset: replaces the startup (file-name) offset; export only.
    offset_seconds: ?f64 = null,
    /// --from/--to: export range [from, to) in video time; export only.
    from_seconds: ?f64 = null,
    to_seconds: ?f64 = null,

    pub fn parse(args: []const []const u8) !Args {
        var result: Args = .{};
        var positional = false;
        var pending: ?enum { ulog, start, export_path, offset, from, to } = null;
        for (args) |arg| {
            if (pending) |kind| {
                if (std.mem.startsWith(u8, arg, "--") or arg.len == 0) return error.InvalidArgument;
                switch (kind) {
                    .ulog => result.ulog = arg,
                    .start => result.start_seconds = try parseSeconds(arg, .nonnegative),
                    .export_path => result.export_path = arg,
                    .offset => result.offset_seconds = try parseSeconds(arg, .signed),
                    .from => result.from_seconds = try parseSeconds(arg, .nonnegative),
                    .to => result.to_seconds = try parseSeconds(arg, .positive),
                }
                pending = null;
            } else if (!positional and std.mem.eql(u8, arg, "--start")) {
                if (result.start_seconds != null) return error.InvalidArgument;
                pending = .start;
            } else if (!positional and std.mem.eql(u8, arg, "--ulog")) {
                if (result.ulog != null) return error.InvalidArgument;
                pending = .ulog;
            } else if (!positional and std.mem.eql(u8, arg, "--export")) {
                if (result.export_path != null) return error.InvalidArgument;
                pending = .export_path;
            } else if (!positional and std.mem.eql(u8, arg, "--offset")) {
                if (result.offset_seconds != null) return error.InvalidArgument;
                pending = .offset;
            } else if (!positional and std.mem.eql(u8, arg, "--from")) {
                if (result.from_seconds != null) return error.InvalidArgument;
                pending = .from;
            } else if (!positional and std.mem.eql(u8, arg, "--to")) {
                if (result.to_seconds != null) return error.InvalidArgument;
                pending = .to;
            } else if (!positional and std.mem.eql(u8, arg, "--")) {
                positional = true;
            } else if (!positional and std.mem.eql(u8, arg, "--smoke-test")) {
                result.smoke_test = true;
            } else if (!positional and std.mem.startsWith(u8, arg, "--")) {
                return error.InvalidArgument;
            } else if (result.path == null) {
                result.path = arg;
            } else return error.InvalidArgument;
        }
        if (pending != null) return error.InvalidArgument;
        if (result.start_seconds != null and result.path == null) return error.InvalidArgument;
        if (result.export_path) |out| {
            // Export needs a video; --from replaces --start; no GUI smoke test.
            if (result.path == null or result.smoke_test or result.start_seconds != null) return error.InvalidArgument;
            if (!std.ascii.endsWithIgnoreCase(out, ".mp4")) return error.InvalidArgument;
        } else if (result.offset_seconds != null or result.from_seconds != null or result.to_seconds != null) {
            // Meaningless in the GUI; ignoring them silently would mislead.
            return error.InvalidArgument;
        }
        if (result.from_seconds) |from| if (result.to_seconds) |to| if (to <= from) return error.InvalidArgument;
        return result;
    }
};

fn parseSeconds(arg: []const u8, comptime rule: enum { nonnegative, positive, signed }) !f64 {
    const seconds = std.fmt.parseFloat(f64, arg) catch return error.InvalidArgument;
    if (!std.math.isFinite(seconds)) return error.InvalidArgument;
    const ok = switch (rule) {
        .nonnegative => seconds >= 0,
        .positive => seconds > 0,
        .signed => @abs(seconds) <= sync_name.max_offset_seconds,
    };
    return if (ok) seconds else error.InvalidArgument;
}

test "startup position requires video and finite nonnegative seconds" {
    try std.testing.expectEqual(@as(f64, 30), (try Args.parse(&.{ "--start", "30", "video.mp4" })).start_seconds.?);
    inline for (.{ "-1", "nan", "inf", "bad", "" }) |value| {
        try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--start", value, "video.mp4" }));
    }
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{"--start"}));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--start", "30" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--start", "1", "--start", "2", "video.mp4" }));
}

test "arguments accept a spaced path and smoke flag" {
    const args = try Args.parse(&.{ "--smoke-test", "a video.mp4" });
    try std.testing.expect(args.smoke_test);
    try std.testing.expectEqualStrings("a video.mp4", args.path.?);
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "a", "b" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{"--unknown"}));
    try std.testing.expectEqualStrings("--video", (try Args.parse(&.{ "--", "--video" })).path.?);
}

test "folder argument uses the same positional slot as video" {
    const args = try Args.parse(&.{ "--start", "30", "--ulog", "override.ulg", "flight folder/" });
    try std.testing.expectEqualStrings("flight folder/", args.path.?);
    try std.testing.expectEqualStrings("override.ulg", args.ulog.?);
    try std.testing.expectEqual(@as(f64, 30), args.start_seconds.?);
}

test "ULog startup rejects repeated and missing source arguments" {
    const a = try Args.parse(&.{ "--smoke-test", "--ulog", "a log.ulg", "video.mp4" });
    try std.testing.expectEqualStrings("a log.ulg", a.ulog.?);
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{"--ulog"}));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--ulog", "--smoke-test" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--ulog", "a", "--ulog", "b" }));
}

test "export takes an mp4 output, a video and optional range and offset" {
    const a = try Args.parse(&.{ "--export", "out.MP4", "--offset", "-2.5", "--from", "30", "--to", "35", "v.mp4" });
    try std.testing.expectEqualStrings("out.MP4", a.export_path.?);
    try std.testing.expectEqual(@as(f64, -2.5), a.offset_seconds.?);
    try std.testing.expectEqual(@as(f64, 30), a.from_seconds.?);
    try std.testing.expectEqual(@as(f64, 35), a.to_seconds.?);
    try std.testing.expectEqualStrings("v.mp4", a.path.?);
    const plain = try Args.parse(&.{ "--export", "o.mp4", "v.mp4" });
    try std.testing.expect(plain.offset_seconds == null and plain.from_seconds == null and plain.to_seconds == null);
}

test "export rejects missing video, non-mp4 output and repeated flags" {
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "out.mp4" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "out.mkv", "v.mp4" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "a.mp4", "--export", "b.mp4", "v.mp4" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "--from", "v.mp4" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "o.mp4", "--offset", "1", "--offset", "2", "v.mp4" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "o.mp4", "--from", "1", "--from", "2", "v.mp4" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "o.mp4", "--to", "1", "--to", "2", "v.mp4" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "o.mp4", "--to" }));
}

test "export excludes smoke test and start; range flags require export" {
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "o.mp4", "--smoke-test", "v.mp4" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "o.mp4", "--start", "3", "v.mp4" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--from", "3", "v.mp4" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--to", "3", "v.mp4" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--offset", "1", "v.mp4" }));
}

test "export range and offset values are validated" {
    inline for (.{ "-1", "nan", "inf", "" }) |value| {
        try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "o.mp4", "--from", value, "v.mp4" }));
    }
    try std.testing.expectEqual(@as(f64, 0), (try Args.parse(&.{ "--export", "o.mp4", "--from", "0", "v.mp4" })).from_seconds.?);
    inline for (.{ "0", "-1", "nan" }) |value| {
        try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "o.mp4", "--to", value, "v.mp4" }));
    }
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "o.mp4", "--from", "5", "--to", "5", "v.mp4" }));
    _ = try Args.parse(&.{ "--export", "o.mp4", "--from", "5", "--to", "5.001", "v.mp4" });
    inline for (.{ "nan", "inf", "1e12" }) |value| {
        try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--export", "o.mp4", "--offset", value, "v.mp4" }));
    }
    try std.testing.expectEqual(@as(f64, -999999999), (try Args.parse(&.{ "--export", "o.mp4", "--offset", "-999999999", "v.mp4" })).offset_seconds.?);
    try std.testing.expectEqual(@as(f64, 0), (try Args.parse(&.{ "--export", "o.mp4", "--offset", "0", "v.mp4" })).offset_seconds.?);
}

test "export keeps --ulog and the -- separator" {
    const a = try Args.parse(&.{ "--export", "o.mp4", "--ulog", "a log.ulg", "--", "--video.mp4" });
    try std.testing.expectEqualStrings("--video.mp4", a.path.?);
    try std.testing.expectEqualStrings("a log.ulg", a.ulog.?);
}
