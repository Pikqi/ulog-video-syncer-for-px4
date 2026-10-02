const std = @import("std");

pub const Args = struct {
    smoke_test: bool = false,
    path: ?[]const u8 = null,

    pub fn parse(args: []const []const u8) !Args {
        var result: Args = .{};
        var positional = false;
        for (args) |arg| {
            if (!positional and std.mem.eql(u8, arg, "--")) {
                positional = true;
            } else if (!positional and std.mem.eql(u8, arg, "--smoke-test")) {
                result.smoke_test = true;
            } else if (!positional and std.mem.startsWith(u8, arg, "--")) {
                return error.InvalidArgument;
            } else if (result.path == null) {
                result.path = arg;
            } else return error.InvalidArgument;
        }
        return result;
    }
};

test "arguments accept a spaced path and smoke flag" {
    const args = try Args.parse(&.{ "--smoke-test", "a video.mp4" });
    try std.testing.expect(args.smoke_test);
    try std.testing.expectEqualStrings("a video.mp4", args.path.?);
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{ "a", "b" }));
    try std.testing.expectError(error.InvalidArgument, Args.parse(&.{"--unknown"}));
    try std.testing.expectEqualStrings("--video", (try Args.parse(&.{ "--", "--video" })).path.?);
}
