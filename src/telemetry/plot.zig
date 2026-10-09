//! Headless, format-independent time-series geometry. Reduce to pixel columns
//! using min/max envelopes, not every Nth sample (which can hide vibration peaks).
const std = @import("std");
const lookup = @import("lookup.zig");
const types = @import("types.zig");

pub const Range = struct {
    start: f64,
    end: f64,

    pub fn fraction(self: Range, time_seconds: f64) f64 {
        return (time_seconds - self.start) / (self.end - self.start);
    }
    pub fn time(self: Range, fraction_value: f64) f64 {
        return self.start + std.math.clamp(fraction_value, 0, 1) * (self.end - self.start);
    }
};
pub const Column = struct {
    min: f32 = std.math.inf(f32),
    max: f32 = -std.math.inf(f32),
    first: f32 = 0,
    last: f32 = 0,
    gap: bool = false,

    pub fn populated(self: Column) bool {
        return self.min <= self.max;
    }
};

pub fn seconds(timestamp_us: u64, origin_us: u64) f64 {
    // Subtract integers before conversion so long-running clocks retain precision.
    return if (timestamp_us >= origin_us)
        @as(f64, @floatFromInt(timestamp_us - origin_us)) / 1e6
    else
        -@as(f64, @floatFromInt(origin_us - timestamp_us)) / 1e6;
}

/// Adapt any normalized stream with a scalar accessor; no parser or UI dependency.
pub fn reduce(comptime T: type, samples: []const types.Sample(T), comptime value: fn (T) f32, origin_us: u64, range: Range, max_gap_us: u64, columns: []Column) void {
    @memset(columns, .{});
    if (columns.len == 0 or range.end <= range.start) return;
    var previous: ?u64 = null;
    for (samples) |sample| {
        const t = seconds(sample.timestamp_us, origin_us);
        if (t < range.start or t > range.end) continue;
        const index = @min(columns.len - 1, @as(usize, @intFromFloat(std.math.clamp(range.fraction(t), 0, 1) * @as(f64, @floatFromInt(columns.len)))));
        const col = &columns[index];
        const v = value(sample.value);
        if (!sample.valid or !std.math.isFinite(v)) {
            col.gap = true;
            previous = null;
            continue;
        }
        if (previous == null or sample.timestamp_us - previous.? > max_gap_us) col.gap = true;
        previous = sample.timestamp_us;
        if (!col.populated()) col.first = v;
        col.last = v;
        col.min = @min(col.min, v);
        col.max = @max(col.max, v);
    }
}

pub fn scalar(v: f32) f32 {
    return v;
}

/// Return the real held sample value at a telemetry time, never a value from
/// the reduced pixel geometry used for drawing.
pub fn hoverValue(samples: []const types.Sample(f32), origin_us: u64, time_seconds: f64, max_age_us: u64) ?f32 {
    const target = lookup.targetTime(origin_us, time_seconds, 0) orelse return null;
    return switch (lookup.at(f32, samples, target, max_age_us)) {
        .available => |value| if (std.math.isFinite(value)) value else null,
        .unavailable => null,
    };
}

test "pixel reduction preserves peaks and invalid gaps" {
    const samples = [_]types.Sample(f32){
        .{ .timestamp_us = 1000000, .value = 1, .valid = true },
        .{ .timestamp_us = 1100000, .value = 100, .valid = true },
        .{ .timestamp_us = 1200000, .value = 0, .valid = false },
        .{ .timestamp_us = 1300000, .value = 2, .valid = true },
    };
    var columns: [1]Column = undefined;
    reduce(f32, &samples, scalar, 1000000, .{ .start = 0, .end = 1 }, 500000, &columns);
    try std.testing.expectEqual(@as(f32, 1), columns[0].min);
    try std.testing.expectEqual(@as(f32, 100), columns[0].max);
    try std.testing.expect(columns[0].gap);
}

test "graph and video seek use inverse offset mapping" {
    const range: Range = .{ .start = 10, .end = 30 };
    const video_position: f64 = 12;
    const offset: f64 = 3;
    try std.testing.expectApproxEqAbs(video_position, range.time(range.fraction(video_position + offset)) - offset, 1e-9);
    try std.testing.expectEqual(@as(f64, -1), seconds(1000000, 2000000));
}

test "hover value uses exact held sample and rejects unavailable data" {
    const samples = [_]types.Sample(f32){
        .{ .timestamp_us = 1_000_000, .value = 1.25, .valid = true },
        .{ .timestamp_us = 1_100_000, .value = 2.5, .valid = true },
        .{ .timestamp_us = 1_200_000, .value = 9, .valid = false },
    };
    try std.testing.expectEqual(@as(?f32, 1.25), hoverValue(&samples, 1_000_000, 0.05, 500_000));
    try std.testing.expectEqual(@as(?f32, 2.5), hoverValue(&samples, 1_000_000, 0.1, 500_000));
    try std.testing.expectEqual(@as(?f32, null), hoverValue(&samples, 1_000_000, 0.2, 500_000));
    try std.testing.expectEqual(@as(?f32, null), hoverValue(&samples, 1_000_000, -0.1, 500_000));
}
