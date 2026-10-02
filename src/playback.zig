const std = @import("std");

pub fn clampSeek(seconds: f64, duration: ?f64) f64 {
    if (!std.math.isFinite(seconds)) return 0;
    return @min(@max(0, seconds), duration orelse std.math.inf(f64));
}

test "seek bounds and nonfinite input" {
    try std.testing.expectEqual(@as(f64, 0), clampSeek(-5, 20));
    try std.testing.expectEqual(@as(f64, 20), clampSeek(30, 20));
    try std.testing.expectEqual(@as(f64, 30), clampSeek(30, null));
    try std.testing.expectEqual(@as(f64, 0), clampSeek(std.math.nan(f64), 20));
}
