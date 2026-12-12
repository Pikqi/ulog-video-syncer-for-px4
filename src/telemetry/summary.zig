const std = @import("std");
const types = @import("types.zig");

pub const Summary = struct {
    duration_s: ?f64 = null,
    distance_m: ?f64 = null,
    altitude_min_m: ?f32 = null,
    altitude_max_m: ?f32 = null,
    /// Range of the height above home/arming (`Altitude.relative_m`).
    height_min_m: ?f32 = null,
    height_max_m: ?f32 = null,
    peak_ground_speed_m_s: ?f32 = null,
    peak_airspeed_m_s: ?f32 = null,
    battery_min_remaining: ?f32 = null,
    battery_max_remaining: ?f32 = null,
};

pub fn calculate(sources: *const types.Sources) Summary {
    var result: Summary = .{};
    var first: ?u64 = null;
    var last: ?u64 = null;
    inline for (types.kinds) |kind| {
        if (@field(sources, @tagName(kind))) |stream| {
            for (stream.samples) |sample| {
                if (!sample.valid) continue;
                first = @min(first orelse sample.timestamp_us, sample.timestamp_us);
                last = @max(last orelse sample.timestamp_us, sample.timestamp_us);
            }
        }
    }
    if (first != null and last != null) result.duration_s = @as(f64, @floatFromInt(last.? - first.?)) / 1_000_000.0;
    if (sources.position) |stream| {
        var previous: ?types.Position = null;
        var total: f64 = 0;
        for (stream.samples) |sample| {
            if (!sample.valid) {
                previous = null;
                continue;
            }
            if (previous) |old| total += distance(old, sample.value);
            previous = sample.value;
        }
        result.distance_m = total;
    }
    if (sources.altitude) |stream| for (stream.samples) |sample| {
        if (!sample.valid) continue;
        result.altitude_min_m = @min(result.altitude_min_m orelse sample.value.amsl_m, sample.value.amsl_m);
        result.altitude_max_m = @max(result.altitude_max_m orelse sample.value.amsl_m, sample.value.amsl_m);
        if (sample.value.relative_m) |h| {
            result.height_min_m = @min(result.height_min_m orelse h, h);
            result.height_max_m = @max(result.height_max_m orelse h, h);
        }
    };
    if (sources.ground_speed) |stream| {
        for (stream.samples) |sample| {
            if (sample.valid) result.peak_ground_speed_m_s = @max(result.peak_ground_speed_m_s orelse sample.value, sample.value);
        }
    }
    if (sources.airspeed) |stream| {
        for (stream.samples) |sample| {
            if (sample.valid) result.peak_airspeed_m_s = @max(result.peak_airspeed_m_s orelse sample.value, sample.value);
        }
    }
    if (sources.battery) |stream| for (stream.samples) |sample| if (sample.valid) {
        result.battery_min_remaining = @min(result.battery_min_remaining orelse sample.value.remaining, sample.value.remaining);
        result.battery_max_remaining = @max(result.battery_max_remaining orelse sample.value.remaining, sample.value.remaining);
    };
    return result;
}

fn distance(a: types.Position, b: types.Position) f64 {
    const radians = std.math.pi / 180.0;
    const lat1 = a.latitude_deg * radians;
    const lat2 = b.latitude_deg * radians;
    const dlat = lat2 - lat1;
    const dlon = (b.longitude_deg - a.longitude_deg) * radians;
    const h = @sin(dlat / 2) * @sin(dlat / 2) + @cos(lat1) * @cos(lat2) * @sin(dlon / 2) * @sin(dlon / 2);
    return 6_371_000.0 * 2.0 * std.math.atan2(@sqrt(h), @sqrt(@max(0.0, 1.0 - h)));
}

test "summary calculates duration, distance, ranges and peaks" {
    var positions = [_]types.Sample(types.Position){
        .{ .timestamp_us = 1_000_000, .value = .{ .latitude_deg = 0, .longitude_deg = 0 }, .valid = true },
        .{ .timestamp_us = 2_000_000, .value = .{ .latitude_deg = 0, .longitude_deg = 0.001 }, .valid = true },
    };
    var speeds = [_]types.Sample(f32){.{ .timestamp_us = 1_000_000, .value = 4, .valid = true }};
    const sources: types.Sources = .{
        .position = .{ .samples = &positions, .path = "position" },
        .ground_speed = .{ .samples = &speeds, .path = "speed" },
    };
    const result = calculate(&sources);
    try std.testing.expect(result.height_max_m == null);
    try std.testing.expectEqual(@as(f64, 1), result.duration_s.?);
    try std.testing.expect(result.distance_m.? > 100);
    try std.testing.expectEqual(@as(f32, 4), result.peak_ground_speed_m_s.?);
}

test "summary height range uses relative altitude and skips samples without a reference" {
    var altitudes = [_]types.Sample(types.Altitude){
        .{ .timestamp_us = 1, .value = .{ .amsl_m = 90 }, .valid = true },
        .{ .timestamp_us = 2, .value = .{ .amsl_m = 84, .relative_m = -0.5 }, .valid = true },
        .{ .timestamp_us = 3, .value = .{ .amsl_m = 117, .relative_m = 32.6 }, .valid = true },
        .{ .timestamp_us = 4, .value = .{ .amsl_m = 500, .relative_m = 400 }, .valid = false },
    };
    const sources: types.Sources = .{ .altitude = .{ .samples = &altitudes, .path = "alt" } };
    const result = calculate(&sources);
    try std.testing.expectEqual(@as(?f32, 84), result.altitude_min_m);
    try std.testing.expectEqual(@as(?f32, 117), result.altitude_max_m);
    try std.testing.expectEqual(@as(?f32, -0.5), result.height_min_m);
    try std.testing.expectEqual(@as(?f32, 32.6), result.height_max_m);
}
