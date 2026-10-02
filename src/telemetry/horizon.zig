//! Display-independent artificial-horizon geometry. PX4 roll/pitch are radians.
const std = @import("std");

pub const Point = struct { x: f32, y: f32 };
pub const width: f32 = 300;
pub const height: f32 = 200;
pub const pixels_per_degree: f32 = 2;

pub fn pitchPixels(pitch: f32) f32 {
    return pitch * (180.0 / std.math.pi) * pixels_per_degree;
}

/// Positive pitch moves the horizon down; positive roll tilts it counterclockwise.
pub fn transform(point: Point, roll: f32, pitch: f32) Point {
    const y = point.y + pitchPixels(pitch);
    return .{ .x = @cos(roll) * point.x + @sin(roll) * y, .y = -@sin(roll) * point.x + @cos(roll) * y };
}

pub const Polygon = struct { points: [8]Point = undefined, len: usize = 0 };

/// Clip the instrument rectangle against the ground side of the horizon.
/// CPU clipping avoids drawing outside the widget even at inverted/extreme attitudes.
pub fn ground(roll: f32, pitch: f32) Polygon {
    const corners = [_]Point{
        .{ .x = -width / 2, .y = -height / 2 },
        .{ .x = width / 2, .y = -height / 2 },
        .{ .x = width / 2, .y = height / 2 },
        .{ .x = -width / 2, .y = height / 2 },
    };
    var result: Polygon = .{};
    var previous = corners[corners.len - 1];
    var previous_distance = distance(previous, roll, pitch);
    for (corners) |current| {
        const current_distance = distance(current, roll, pitch);
        if ((current_distance >= 0) != (previous_distance >= 0)) {
            const t = previous_distance / (previous_distance - current_distance);
            result.points[result.len] = .{ .x = previous.x + t * (current.x - previous.x), .y = previous.y + t * (current.y - previous.y) };
            result.len += 1;
        }
        if (current_distance >= 0) {
            result.points[result.len] = current;
            result.len += 1;
        }
        previous = current;
        previous_distance = current_distance;
    }
    return result;
}

fn distance(point: Point, roll: f32, pitch: f32) f32 {
    return @sin(roll) * point.x + @cos(roll) * point.y - pitchPixels(pitch);
}

test "horizon pitch and roll match aircraft instrument conventions" {
    const level = transform(.{ .x = 0, .y = 0 }, 0, 0);
    try std.testing.expectEqual(@as(f32, 0), level.y);
    const nose_up = transform(.{ .x = 0, .y = 0 }, 0, std.math.pi / 18.0);
    try std.testing.expectApproxEqAbs(@as(f32, 20), nose_up.y, 0.001);
    const right_bank = transform(.{ .x = 50, .y = 0 }, std.math.pi / 6.0, 0);
    try std.testing.expect(right_bank.y < 0);
    try std.testing.expectEqual(@as(usize, 4), ground(0, 0).len);
    try std.testing.expectEqual(@as(usize, 0), ground(0, std.math.pi / 2.0).len);
    try std.testing.expectEqual(@as(usize, 4), ground(0, -std.math.pi / 2.0).len);
    const inverted = ground(std.math.pi, 0);
    for (inverted.points[0..inverted.len]) |point| try std.testing.expect(point.y <= 0.001);
}

test "ground polygon stays bounded across steep and inverted attitudes" {
    for ([_]f32{ -180, -90, -45, 0, 45, 90, 180 }) |roll| {
        for ([_]f32{ -90, -45, 0, 45, 90 }) |pitch| {
            const polygon = ground(roll * (std.math.pi / 180.0), pitch * (std.math.pi / 180.0));
            try std.testing.expect(polygon.len <= 5);
            for (polygon.points[0..polygon.len]) |point| {
                try std.testing.expect(std.math.isFinite(point.x) and std.math.isFinite(point.y));
                try std.testing.expect(@abs(point.x) <= width / 2 + 0.001);
                try std.testing.expect(@abs(point.y) <= height / 2 + 0.001);
            }
        }
    }
}
