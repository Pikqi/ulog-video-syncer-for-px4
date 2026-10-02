const std = @import("std");
const types = @import("types.zig");

pub const Point = struct { x: f32, y: f32 };
pub const Bounds = struct { min_x: f64, max_x: f64, min_y: f64, max_y: f64 };

pub fn bounds(samples: []const types.Sample(types.Position)) ?Bounds {
    var result: ?Bounds = null;
    for (samples) |sample| {
        if (!sample.valid) continue;
        const x = sample.value.longitude_deg;
        const y = sample.value.latitude_deg;
        if (result) |*b| {
            b.min_x = @min(b.min_x, x);
            b.max_x = @max(b.max_x, x);
            b.min_y = @min(b.min_y, y);
            b.max_y = @max(b.max_y, y);
        } else result = .{ .min_x = x, .max_x = x, .min_y = y, .max_y = y };
    }
    return result;
}

pub fn project(position: types.Position, b: Bounds, width: f32, height: f32, padding: f32) Point {
    const span_x = @max(b.max_x - b.min_x, 0.00000001);
    const span_y = @max(b.max_y - b.min_y, 0.00000001);
    const scale = @min((@as(f64, width) - padding * 2) / span_x, (@as(f64, height) - padding * 2) / span_y);
    const used_w = span_x * scale;
    const used_h = span_y * scale;
    return .{
        .x = @floatCast(padding + (@as(f64, width) - padding * 2 - used_w) / 2 + (position.longitude_deg - b.min_x) * scale),
        .y = @floatCast(padding + (@as(f64, height) - padding * 2 - used_h) / 2 + (b.max_y - position.latitude_deg) * scale),
    };
}

test "path bounds and projection preserve aspect fit" {
    const samples = [_]types.Sample(types.Position){
        .{ .timestamp_us = 1, .value = .{ .latitude_deg = 10, .longitude_deg = 20 }, .valid = true },
        .{ .timestamp_us = 2, .value = .{ .latitude_deg = 11, .longitude_deg = 22 }, .valid = true },
    };
    const b = bounds(&samples).?;
    const p = project(samples[0].value, b, 200, 100, 5);
    try std.testing.expect(p.x >= 5 and p.x <= 195 and p.y >= 5 and p.y <= 95);
}
