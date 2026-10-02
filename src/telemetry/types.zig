const std = @import("std");

pub const Sticks = struct { roll: f32, pitch: f32, yaw: f32, throttle: f32 };
pub const Kind = enum { sticks, airspeed };
pub fn Value(comptime kind: Kind) type {
    return if (kind == .sticks) Sticks else f32;
}
pub fn Sample(comptime T: type) type {
    return struct { timestamp_us: u64, value: T, valid: bool };
}
pub fn Stream(comptime T: type) type {
    return struct {
        samples: []Sample(T),
        path: []const u8,
        max_age_us: u64 = 500_000,

        /// Importers must supply nonempty, sorted samples in a common microsecond
        /// clock: axes -1..1, throttle 0..1, indicated airspeed in m/s.
        pub fn validate(self: @This()) !void {
            if (self.samples.len == 0) return error.NoSamples;
            var previous: u64 = 0;
            for (self.samples) |sample| {
                if (sample.timestamp_us < previous) return error.DecreasingTimestamp;
                previous = sample.timestamp_us;
                if (!sample.valid) continue;
                if (T == Sticks) {
                    const v = sample.value;
                    for ([_]f32{ v.roll, v.pitch, v.yaw }) |axis| {
                        if (!std.math.isFinite(axis) or @abs(axis) > 1.001) return error.InvalidNormalizedValue;
                    }
                    if (!std.math.isFinite(v.throttle) or v.throttle < 0 or v.throttle > 1.001) return error.InvalidNormalizedValue;
                } else {
                    if (!std.math.isFinite(sample.value) or sample.value < 0) return error.InvalidNormalizedValue;
                }
            }
        }

        pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            allocator.free(self.samples);
            allocator.free(self.path);
        }
    };
}
pub const Reason = enum { not_loaded, no_video_position, outside_range, invalid_sample, stale_sample };
pub fn Result(comptime T: type) type {
    return union(enum) { available: T, unavailable: Reason };
}
pub const Snapshot = struct {
    sticks: Result(Sticks) = .{ .unavailable = .not_loaded },
    airspeed: Result(f32) = .{ .unavailable = .not_loaded },
};

test "stream contract rejects unsorted and nonnormalized samples" {
    var samples = [_]Sample(f32){
        .{ .timestamp_us = 20, .value = 4, .valid = true },
        .{ .timestamp_us = 10, .value = 4, .valid = true },
    };
    const stream: Stream(f32) = .{ .samples = &samples, .path = "memory" };
    try std.testing.expectError(error.DecreasingTimestamp, stream.validate());
    samples[1].timestamp_us = 30;
    samples[1].value = std.math.nan(f32);
    try std.testing.expectError(error.InvalidNormalizedValue, stream.validate());
    samples[1].valid = false;
    try stream.validate();
}
