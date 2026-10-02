const std = @import("std");

pub const speed_steps = [_]f64{ 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4 };

pub fn clampSpeed(speed: f64) f64 {
    if (!std.math.isFinite(speed)) return 1;
    return std.math.clamp(speed, speed_steps[0], speed_steps[speed_steps.len - 1]);
}

pub fn stepSpeed(speed: f64, increase: bool) f64 {
    const current = clampSpeed(speed);
    if (increase) {
        for (speed_steps) |step| {
            if (step > current) return step;
        }
        return speed_steps[speed_steps.len - 1];
    }
    var index = speed_steps.len;
    while (index > 0) {
        index -= 1;
        if (speed_steps[index] < current) return speed_steps[index];
    }
    return speed_steps[0];
}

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

test "speed stepping and bounds" {
    try std.testing.expectEqual(@as(f64, 1.25), stepSpeed(1, true));
    try std.testing.expectEqual(@as(f64, 0.75), stepSpeed(1, false));
    try std.testing.expectEqual(@as(f64, 1.25), stepSpeed(1.1, true));
    try std.testing.expectEqual(@as(f64, 1), stepSpeed(1.1, false));
    try std.testing.expectEqual(@as(f64, 4), stepSpeed(4, true));
    try std.testing.expectEqual(@as(f64, 0.25), stepSpeed(0.25, false));
    try std.testing.expectEqual(@as(f64, 0.25), clampSpeed(-1));
    try std.testing.expectEqual(@as(f64, 4), clampSpeed(100));
    try std.testing.expectEqual(@as(f64, 1), clampSpeed(std.math.nan(f64)));
    try std.testing.expectEqual(@as(f64, 1), clampSpeed(std.math.inf(f64)));
    for (speed_steps[0 .. speed_steps.len - 1], speed_steps[1..]) |lower, upper| {
        try std.testing.expectEqual(upper, stepSpeed(lower, true));
        try std.testing.expectEqual(lower, stepSpeed(upper, false));
    }
}
