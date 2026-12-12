const std = @import("std");
const types = @import("types.zig");
const lookup = @import("lookup.zig");
const Session = @This();

allocator: std.mem.Allocator,
sticks: ?types.Stream(types.Sticks) = null,
airspeed: ?types.Stream(f32) = null,
attitude: ?types.Stream(types.Attitude) = null,
altitude: ?types.Stream(types.Altitude) = null,
position: ?types.Stream(types.Position) = null,
ground_speed: ?types.Stream(f32) = null,
battery: ?types.Stream(types.Battery) = null,
flight_mode: ?types.Stream(types.FlightMode) = null,
vibration: ?types.Stream(f32) = null,
revision: u64 = 0,
origin_us: u64 = 0,
offset_seconds: f64 = 0,
message: [512:0]u8 = @splat(0),

pub fn deinit(self: *Session) void {
    inline for (types.kinds) |kind| {
        const destination = &@field(self, @tagName(kind));
        if (destination.*) |*stream| stream.deinit(self.allocator);
        destination.* = null;
    }
}

/// Takes ownership on success only. Stream memory must use this session's allocator.
/// Validation failure leaves both the caller's stream and existing session intact.
pub fn replace(self: *Session, comptime kind: types.Kind, stream: types.Stream(types.Value(kind))) !void {
    try stream.validate();
    const destination = &@field(self, @tagName(kind));
    if (destination.*) |*old| old.deinit(self.allocator);
    destination.* = stream;
    self.sourcesChanged();
}

/// Complete source-set transaction: null clears that old source. Caller retains
/// ownership of every candidate on failure; no allocation occurs during commit.
pub fn replaceSources(self: *Session, sources: types.Sources) !void {
    var any = false;
    inline for (types.kinds) |kind| {
        if (@field(sources, @tagName(kind))) |s| {
            try s.validate();
            any = true;
        }
    }
    if (!any) return error.NoSelectedStreams;
    self.deinit();
    inline for (types.kinds) |kind| @field(self, @tagName(kind)) = @field(sources, @tagName(kind));
    self.sourcesChanged();
}

pub fn unload(self: *Session, comptime kind: types.Kind) void {
    const destination = &@field(self, @tagName(kind));
    if (destination.*) |*old| old.deinit(self.allocator);
    destination.* = null;
    self.sourcesChanged();
}

/// Graph-only import: drops every overlay stream and adopts the graphs' time
/// origin. Like any source change it resets the offset.
pub fn clearToOrigin(self: *Session, origin_us: u64) void {
    self.deinit();
    self.origin_us = origin_us;
    self.offset_seconds = 0;
    self.revision +%= 1;
}

fn sourcesChanged(self: *Session) void {
    self.revision +%= 1;
    var origin: ?u64 = null;
    inline for (types.kinds) |kind| {
        if (@field(self, @tagName(kind))) |stream| origin = @min(origin orelse stream.samples[0].timestamp_us, stream.samples[0].timestamp_us);
    }
    self.origin_us = origin orelse 0;
    self.offset_seconds = 0;
    _ = std.mem.printSentinel(&self.message, "Telemetry sources changed; offset reset to zero.", .{}, 0) catch unreachable;
}

pub fn snapshot(self: *const Session, position: ?f64) types.Snapshot {
    var result: types.Snapshot = .{};
    const target = if (position) |p| lookup.targetTime(self.origin_us, p, self.offset_seconds) else null;
    const reason: types.Reason = if (position == null) .no_video_position else .outside_range;
    inline for (types.kinds) |kind| {
        if (@field(self, @tagName(kind))) |stream| @field(result, @tagName(kind)) = if (target) |t| lookup.at(types.Value(kind), stream.samples, t, stream.max_age_us) else .{ .unavailable = reason };
    }
    return result;
}

/// Latest sample timestamp across loaded streams, or null when none are.
/// Validated streams are nonempty and sorted, so the last sample is the latest.
pub fn endUs(self: *const Session) ?u64 {
    var end: ?u64 = null;
    inline for (types.kinds) |kind| {
        if (@field(self, @tagName(kind))) |stream| {
            const last = stream.samples[stream.samples.len - 1].timestamp_us;
            end = @max(end orelse 0, last);
        }
    }
    return end;
}

fn testStream(comptime T: type, allocator: std.mem.Allocator, path: []const u8, samples: []const types.Sample(T)) !types.Stream(T) {
    const owned = try allocator.dupe(types.Sample(T), samples);
    errdefer allocator.free(owned);
    return .{ .samples = owned, .path = try allocator.dupe(u8, path) };
}

test "end timestamp spans all loaded streams" {
    var session: Session = .{ .allocator = std.testing.allocator };
    defer session.deinit();
    try std.testing.expect(session.endUs() == null);
    try session.replace(.airspeed, try testStream(f32, session.allocator, "air", &.{.{ .timestamp_us = 2_000_000, .value = 4, .valid = true }}));
    try session.replace(.battery, try testStream(types.Battery, session.allocator, "bat", &.{.{ .timestamp_us = 3_000_000, .value = .{ .voltage_v = 12, .current_a = 1, .remaining = 1 }, .valid = true }}));
    try std.testing.expectEqual(@as(u64, 3_000_000), session.endUs().?);
    session.unload(.battery);
    try std.testing.expectEqual(@as(u64, 2_000_000), session.endUs().?);
}

test "extended source transaction preserves all sources on validation failure" {
    var s: Session = .{ .allocator = std.testing.allocator };
    defer s.deinit();
    try s.replace(.altitude, try testStream(types.Altitude, s.allocator, "alt", &.{.{ .timestamp_us = 100, .value = .{ .amsl_m = -20 }, .valid = true }}));
    s.offset_seconds = 4;
    var candidates: types.Sources = .{};
    defer candidates.deinit(s.allocator);
    candidates.ground_speed = try testStream(f32, s.allocator, "speed", &.{.{ .timestamp_us = 50, .value = 5, .valid = true }});
    candidates.battery = try testStream(types.Battery, s.allocator, "bad", &.{.{ .timestamp_us = 50, .value = .{ .voltage_v = 12, .current_a = 1, .remaining = 2 }, .valid = true }});
    try std.testing.expectError(error.InvalidNormalizedValue, s.replaceSources(candidates));
    try std.testing.expectEqual(@as(f64, 4), s.offset_seconds);
    try std.testing.expectEqual(@as(u64, 100), s.origin_us);
    try std.testing.expectEqualStrings("alt", s.altitude.?.path);
    try std.testing.expect(s.ground_speed == null and s.battery == null);
    candidates.battery.?.deinit(s.allocator);
    candidates.battery = null;
    try s.replaceSources(candidates);
    candidates = .{};
    try std.testing.expect(s.altitude == null);
    try std.testing.expectEqual(@as(u64, 50), s.origin_us);
    try std.testing.expectEqual(@as(f64, 0), s.offset_seconds);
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
    try std.testing.expectError(error.NoSamples, s.replaceSources(.{ .sticks = sticks, .airspeed = bad }));
    try std.testing.expectEqual(@as(f64, 7), s.offset_seconds);
    try std.testing.expectEqual(@as(u64, 200), s.origin_us);
    try std.testing.expectEqualStrings("old", s.airspeed.?.path);
    try std.testing.expect(s.sticks == null);
    try std.testing.expectError(error.NoSelectedStreams, s.replaceSources(.{}));
    try s.replaceSources(.{ .sticks = sticks });
    sticks = undefined;
    try std.testing.expect(s.airspeed == null);
    try std.testing.expectEqual(@as(u64, 100), s.origin_us);
    try std.testing.expectEqual(@as(f64, 0), s.offset_seconds);
}

test "graph-only reset drops streams, adopts the origin and resets offset" {
    var s: Session = .{ .allocator = std.testing.allocator };
    defer s.deinit();
    try s.replace(.airspeed, try testStream(f32, s.allocator, "air", &.{.{ .timestamp_us = 200, .value = 3, .valid = true }}));
    s.offset_seconds = 5;
    const revision = s.revision;
    s.clearToOrigin(1_000);
    try std.testing.expect(s.airspeed == null);
    try std.testing.expectEqual(@as(u64, 1_000), s.origin_us);
    try std.testing.expectEqual(@as(f64, 0), s.offset_seconds);
    try std.testing.expect(s.revision != revision);
}
