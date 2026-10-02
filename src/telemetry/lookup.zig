const std = @import("std");
const types = @import("types.zig");

pub fn targetTime(origin: u64, position: f64, offset: f64) ?u64 {
    const delta = @round((position + offset) * 1_000_000);
    if (!std.math.isFinite(delta) or @abs(delta) >= 18446744073709551616.0) return null;
    const amount: u64 = @intFromFloat(@abs(delta));
    return if (delta < 0) std.math.sub(u64, origin, amount) catch null else std.math.add(u64, origin, amount) catch null;
}

pub fn at(comptime T: type, samples: []const types.Sample(T), target: u64, max_age: u64) types.Result(T) {
    if (samples.len == 0 or target < samples[0].timestamp_us or target > samples[samples.len - 1].timestamp_us) return .{ .unavailable = .outside_range };
    var low: usize = 0;
    var high = samples.len;
    while (low < high) {
        const mid = low + (high - low) / 2;
        if (samples[mid].timestamp_us <= target) low = mid + 1 else high = mid;
    }
    const sample = samples[low - 1];
    if (!sample.valid) return .{ .unavailable = .invalid_sample };
    if (target - sample.timestamp_us > max_age) return .{ .unavailable = .stale_sample };
    return .{ .available = sample.value };
}

test "boundaries duplicates invalid and stale" {
    const s = [_]types.Sample(f32){
        .{ .timestamp_us = 10, .value = 1, .valid = true },
        .{ .timestamp_us = 10, .value = 2, .valid = true },
        .{ .timestamp_us = 20, .value = 3, .valid = false },
        .{ .timestamp_us = 40, .value = 4, .valid = true },
    };
    try std.testing.expectEqual(@as(f32, 2), at(f32, &s, 10, 5).available);
    try std.testing.expectEqual(types.Reason.stale_sample, at(f32, &s, 16, 5).unavailable);
    try std.testing.expectEqual(types.Reason.invalid_sample, at(f32, &s, 20, 5).unavailable);
    try std.testing.expectEqual(types.Reason.outside_range, at(f32, &s, 41, 5).unavailable);
    try std.testing.expectEqual(@as(f32, 4), at(f32, &s, 40, 5).available);
}

test "offset arithmetic is checked" {
    try std.testing.expectEqual(@as(?u64, 2_000_000), targetTime(1_000_000, 2, -1));
    try std.testing.expect(targetTime(0, 0, -1) == null);
    try std.testing.expect(targetTime(std.math.maxInt(u64), 1, 0) == null);
    try std.testing.expect(targetTime(0, std.math.inf(f64), 0) == null);
}
