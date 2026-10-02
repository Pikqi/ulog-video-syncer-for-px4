const std = @import("std");
const types = @import("types.zig");
const lookup = @import("lookup.zig");
const Session = @This();

allocator: std.mem.Allocator,
sticks: ?types.Stream(types.Sticks) = null,
airspeed: ?types.Stream(f32) = null,
origin_us: u64 = 0,
offset_seconds: f64 = 0,
message: [512:0]u8 = @splat(0),

pub fn deinit(self: *Session) void {
    if (self.sticks) |*stream| stream.deinit(self.allocator);
    if (self.airspeed) |*stream| stream.deinit(self.allocator);
}

/// Takes ownership on success only. Stream memory must use this session's allocator.
/// Validation failure leaves both the caller's stream and existing session intact.
pub fn replace(self: *Session, comptime kind: types.Kind, stream: types.Stream(types.Value(kind))) !void {
    try stream.validate();
    const destination = if (kind == .sticks) &self.sticks else &self.airspeed;
    if (destination.*) |*old| old.deinit(self.allocator);
    destination.* = stream;
    self.sourcesChanged();
}

/// Complete source-set transaction: null clears that old source. Caller retains
/// ownership of every candidate on failure; no allocation occurs during commit.
pub fn replaceAll(self: *Session, sticks: ?types.Stream(types.Sticks), airspeed: ?types.Stream(f32)) !void {
    if (sticks == null and airspeed == null) return error.NoSelectedStreams;
    if (sticks) |s| try s.validate();
    if (airspeed) |s| try s.validate();
    self.deinit();
    self.sticks = sticks;
    self.airspeed = airspeed;
    self.sourcesChanged();
}

pub fn unload(self: *Session, comptime kind: types.Kind) void {
    const destination = if (kind == .sticks) &self.sticks else &self.airspeed;
    if (destination.*) |*old| old.deinit(self.allocator);
    destination.* = null;
    self.sourcesChanged();
}

fn sourcesChanged(self: *Session) void {
    var origin: ?u64 = null;
    if (self.sticks) |stream| origin = stream.samples[0].timestamp_us;
    if (self.airspeed) |stream| origin = @min(origin orelse stream.samples[0].timestamp_us, stream.samples[0].timestamp_us);
    self.origin_us = origin orelse 0;
    self.offset_seconds = 0;
    _ = std.fmt.bufPrintZ(&self.message, "Telemetry sources changed; offset reset to zero.", .{}) catch unreachable;
}

pub fn snapshot(self: *const Session, position: ?f64) types.Snapshot {
    var result: types.Snapshot = .{};
    const target = if (position) |p| lookup.targetTime(self.origin_us, p, self.offset_seconds) else null;
    const reason: types.Reason = if (position == null) .no_video_position else .outside_range;
    if (self.sticks) |stream| result.sticks = if (target) |t| lookup.at(types.Sticks, stream.samples, t, stream.max_age_us) else .{ .unavailable = reason };
    if (self.airspeed) |stream| result.airspeed = if (target) |t| lookup.at(f32, stream.samples, t, stream.max_age_us) else .{ .unavailable = reason };
    return result;
}

fn testStream(comptime T: type, allocator: std.mem.Allocator, path: []const u8, samples: []const types.Sample(T)) !types.Stream(T) {
    const owned = try allocator.dupe(types.Sample(T), samples);
    errdefer allocator.free(owned);
    return .{ .samples = owned, .path = try allocator.dupe(u8, path) };
}

test "failed replacement preserves stream and offset" {
    var session: Session = .{ .allocator = std.testing.allocator };
    defer session.deinit();
    try session.replace(.airspeed, try testStream(f32, session.allocator, "a", &.{.{ .timestamp_us = 100, .value = 4, .valid = true }}));
    session.offset_seconds = 3;
    var bad = try testStream(f32, session.allocator, "bad", &.{});
    defer bad.deinit(session.allocator);
    try std.testing.expectError(error.NoSamples, session.replace(.airspeed, bad));
    try std.testing.expectEqual(@as(f64, 3), session.offset_seconds);
    try std.testing.expectEqualStrings("a", session.airspeed.?.path);
    session.unload(.airspeed);
    try std.testing.expectEqual(@as(f64, 0), session.offset_seconds);
}

test "shared origin, paused offset queries, and independent availability" {
    var session: Session = .{ .allocator = std.testing.allocator };
    defer session.deinit();
    try session.replace(.airspeed, try testStream(f32, session.allocator, "air", &.{
        .{ .timestamp_us = 2000000, .value = 4, .valid = true },
        .{ .timestamp_us = 2200000, .value = 6, .valid = true },
    }));
    session.offset_seconds = 3;
    try session.replace(.sticks, try testStream(types.Sticks, session.allocator, "sticks", &.{
        .{ .timestamp_us = 1000000, .value = .{ .roll = 0, .pitch = 0, .yaw = 0, .throttle = 0 }, .valid = true },
        .{ .timestamp_us = 1200000, .value = .{ .roll = 1, .pitch = 0, .yaw = 0, .throttle = 1 }, .valid = true },
    }));
    try std.testing.expectEqual(@as(u64, 1000000), session.origin_us);
    try std.testing.expectEqual(@as(f64, 0), session.offset_seconds);
    try std.testing.expectEqual(@as(f32, 0), session.snapshot(0).sticks.available.roll);
    session.offset_seconds = 0.2;
    try std.testing.expectEqual(@as(f32, 1), session.snapshot(0).sticks.available.roll);
    try std.testing.expectEqual(types.Reason.outside_range, session.snapshot(0).airspeed.unavailable);
    session.offset_seconds = 1;
    try std.testing.expectEqual(@as(f32, 4), session.snapshot(0).airspeed.available);
    try std.testing.expectEqual(types.Reason.outside_range, session.snapshot(0).sticks.unavailable);
    session.unload(.sticks);
    try std.testing.expectEqual(@as(u64, 2000000), session.origin_us);
    try std.testing.expectEqual(@as(f64, 0), session.offset_seconds);
}

fn replacementAllocationTest(allocator: std.mem.Allocator) !void {
    var session: Session = .{ .allocator = allocator };
    defer session.deinit();
    const samples = [_]types.Sample(f32){.{ .timestamp_us = 100, .value = 4, .valid = true }};
    try session.replace(.airspeed, try testStream(f32, allocator, "first", &samples));
    try session.replace(.airspeed, try testStream(f32, allocator, "second", &samples));
}

test "transactional replacement handles every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, replacementAllocationTest, .{});
}

test "whole set replacement is atomic and absent candidate clears old source" {
    var s: Session = .{ .allocator = std.testing.allocator };
    defer s.deinit();
    try s.replace(.airspeed, try testStream(f32, s.allocator, "old", &.{.{ .timestamp_us = 200, .value = 3, .valid = true }}));
    s.offset_seconds = 7;
    var sticks = try testStream(types.Sticks, s.allocator, "new", &.{.{ .timestamp_us = 100, .value = .{ .roll = 0, .pitch = 0, .yaw = 0, .throttle = 0 }, .valid = true }});
    var bad = try testStream(f32, s.allocator, "bad", &.{});
    defer bad.deinit(s.allocator);
    try std.testing.expectError(error.NoSamples, s.replaceAll(sticks, bad));
    try std.testing.expectEqual(@as(f64, 7), s.offset_seconds);
    try std.testing.expectEqual(@as(u64, 200), s.origin_us);
    try std.testing.expectEqualStrings("old", s.airspeed.?.path);
    try std.testing.expect(s.sticks == null);
    try std.testing.expectError(error.NoSelectedStreams, s.replaceAll(null, null));
    try s.replaceAll(sticks, null);
    sticks = undefined;
    try std.testing.expect(s.airspeed == null);
    try std.testing.expectEqual(@as(u64, 100), s.origin_us);
    try std.testing.expectEqual(@as(f64, 0), s.offset_seconds);
}
