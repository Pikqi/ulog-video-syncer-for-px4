const std = @import("std");

pub const Args = struct {
    smoke_test: bool = false,
    path: ?[]const u8 = null,
    sticks_csv: ?[]const u8 = null,
    airspeed_csv: ?[]const u8 = null,
    ulog: ?[]const u8 = null,
    start_seconds: ?f64 = null,

    pub fn parse(args: []const []const u8) !Args {
        var result: Args = .{};
        var positional = false;
        var pending: ?enum { sticks, airspeed, ulog, start } = null;
        for (args) |arg| {
            if (pending) |kind| {
                if (std.mem.startsWith(u8, arg, "--") or arg.len == 0) return error.InvalidArgument;
                switch (kind) {
                    .sticks => result.sticks_csv = arg,
                    .airspeed => result.airspeed_csv = arg,
                    .ulog => result.ulog = arg,
                    .start => {
                        const seconds = std.fmt.parseFloat(f64, arg) catch return error.InvalidArgument;
                        if (!std.math.isFinite(seconds) or seconds < 0) return error.InvalidArgument;
                        result.start_seconds = seconds;
                    },
                }
                pending = null;
            } else if (!positional and std.mem.eql(u8, arg, "--start")) {
                if (result.start_seconds != null) return error.InvalidArgument;
                pending = .start;
            } else if (!positional and std.mem.eql(u8, arg, "--ulog")) {
                if (result.ulog != null) return error.InvalidArgument;
                pending = .ulog;
            } else if (!positional and std.mem.eql(u8, arg, "--sticks-csv")) {
                if (result.sticks_csv != null) return error.InvalidArgument;
                pending = .sticks;
            } else if (!positional and std.mem.eql(u8, arg, "--airspeed-csv")) {
                if (result.airspeed_csv != null) return error.InvalidArgument;
                pending = .airspeed;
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
        if (result.ulog != null and (result.sticks_csv != null or result.airspeed_csv != null)) return error.InvalidArgument;
        return result;
    }
};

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

test "CSV flags require values and allow video" {
    const args = try Args.parse(&.{ "--sticks-csv", "sticks.csv", "--airspeed-csv", "air.csv", "video.mp4" });
    try std.testing.expectEqualStrings("sticks.csv", args.sticks_csv.?);
    try std.testing.expectEqualStrings("air.csv", args.airspeed_csv.?);
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{"--sticks-csv"}));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--sticks-csv", "a", "--sticks-csv", "b" }));
}

test "ULog startup rejects ambiguous repeated and missing source arguments" {
    const a = try Args.parse(&.{ "--smoke-test", "--ulog", "a log.ulg", "video.mp4" });
    try std.testing.expectEqualStrings("a log.ulg", a.ulog.?);
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{"--ulog"}));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--ulog", "--smoke-test" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--ulog", "a", "--ulog", "b" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--ulog", "a", "--sticks-csv", "b" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "--airspeed-csv", "a", "--ulog", "b" }));
}
