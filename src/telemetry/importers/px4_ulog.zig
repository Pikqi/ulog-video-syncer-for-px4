const std = @import("std");
const ulog = @import("../../ulog.zig");
const types = @import("../types.zig");

pub const Selection = struct { sticks: ?u8 = null, airspeed: ?u8 = null };
pub const Candidate = struct {
    sticks: ?types.Stream(types.Sticks) = null,
    airspeed: ?types.Stream(f32) = null,
    pub fn deinit(self: *Candidate, a: std.mem.Allocator) void {
        if (self.sticks) |*s| s.deinit(a);
        if (self.airspeed) |*s| s.deinit(a);
        self.* = .{};
    }
};
pub fn topicName(comptime kind: types.Kind) []const u8 {
    return if (kind == .sticks) "manual_control_setpoint" else "airspeed_validated";
}
fn names(comptime kind: types.Kind) []const []const u8 {
    return if (kind == .sticks) &.{ "roll", "pitch", "yaw", "throttle" } else &.{"indicated_airspeed_m_s"};
}
fn validity(comptime kind: types.Kind) []const u8 {
    return if (kind == .sticks) "valid" else "airspeed_sensor_measurement_valid";
}
fn profile(comptime kind: types.Kind, c: *ulog.Catalog, id: usize, d: *ulog.Diagnostic) !void {
    _ = try ulog.schema.requireField(c, id, "timestamp", .uint64_t, d);
    _ = try ulog.schema.requireField(c, id, validity(kind), .bool, d);
    for (names(kind)) |name| _ = try ulog.schema.requireField(c, id, name, .float, d);
}
pub fn compatible(comptime kind: types.Kind, c: *ulog.Catalog, topic_id: usize) bool {
    const topic = c.topics.items[topic_id];
    if (!std.mem.eql(u8, topic.name, topicName(kind))) return false;
    var d: ulog.Diagnostic = .{};
    profile(kind, c, topic.schema_id orelse return false, &d) catch return false;
    return true;
}
pub fn defaults(c: *ulog.Catalog) Selection {
    var result: Selection = .{};
    for (c.topics.items, 0..) |topic, i| {
        if (topic.multi_id != 0 or topic.records == 0) continue;
        if (compatible(.sticks, c, i)) result.sticks = 0;
        if (compatible(.airspeed, c, i)) result.airspeed = 0;
    }
    return result;
}
const Extractor = struct {
    allocator: std.mem.Allocator,
    selection: Selection,
    limits: ulog.Limits,
    sticks: std.ArrayList(types.Sample(types.Sticks)) = .empty,
    airspeed: std.ArrayList(types.Sample(f32)) = .empty,
    bytes: usize = 0,

    pub fn data(self: *@This(), c: *ulog.Catalog, topic_id: usize, payload: []const u8, d: *ulog.Diagnostic) !void {
        const topic = c.topics.items[topic_id];
        inline for (.{ types.Kind.sticks, types.Kind.airspeed }) |kind| {
            const instance = if (kind == .sticks) self.selection.sticks else self.selection.airspeed;
            if (instance != null and instance.? == topic.multi_id and std.mem.eql(u8, topic.name, topicName(kind))) {
                const id = topic.schema_id orelse return error.MissingTopicSchema;
                try profile(kind, c, id, d);
                try ulog.decode.validatePayload(try ulog.schema.resolveLayout(c, id), payload);
                d.setField("timestamp");
                const time = try ulog.decode.timestamp(payload, try ulog.schema.findField(c, id, "timestamp"));
                const list = if (kind == .sticks) &self.sticks else &self.airspeed;
                if (list.items.len > 0 and time < list.items[list.items.len - 1].timestamp_us) return error.DecreasingTimestamp;
                d.setField(validity(kind));
                var valid = try ulog.decode.boolean(payload, try ulog.schema.findField(c, id, validity(kind)));
                var values: [if (kind == .sticks) 4 else 1]f32 = undefined;
                for (names(kind), 0..) |name, i| {
                    d.setField(name);
                    values[i] = try ulog.decode.float(payload, try ulog.schema.findField(c, id, name));
                    if (!std.math.isFinite(values[i])) valid = false;
                    if (kind == .sticks and std.math.isFinite(values[i]) and @abs(values[i]) > 1.001) return error.AxisOutOfRange;
                }
                const value: types.Value(kind) = if (kind == .sticks) .{ .roll = values[0], .pitch = values[1], .yaw = values[2], .throttle = (values[3] + 1) / 2 } else values[0];
                if (kind == .airspeed and std.math.isFinite(values[0]) and values[0] < 0) valid = false;
                if (list.items.len >= self.limits.samples) return error.TooManySamples;
                const size = @sizeOf(types.Sample(types.Value(kind)));
                if (size > self.limits.sample_bytes -| self.bytes) return error.SampleAllocationLimit;
                self.bytes += size;
                try list.append(self.allocator, .{ .timestamp_us = time, .value = value, .valid = valid });
            }
        }
    }
};
fn stream(comptime T: type, a: std.mem.Allocator, list: *std.ArrayList(types.Sample(T)), path: []const u8) !types.Stream(T) {
    if (list.items.len == 0) return error.NoSamples;
    const owned_path = try a.dupe(u8, path);
    errdefer a.free(owned_path);
    return .{ .samples = try list.toOwnedSlice(a), .path = owned_path };
}
pub fn extract(io: std.Io, allocator: std.mem.Allocator, inspected: *const ulog.Catalog, selection: Selection, d: *ulog.Diagnostic) !Candidate {
    if (selection.sticks == null and selection.airspeed == null) return error.NoSelectedStreams;
    var e: Extractor = .{ .allocator = allocator, .selection = selection, .limits = inspected.limits };
    defer e.sticks.deinit(allocator);
    defer e.airspeed.deinit(allocator);
    var rebuilt = try ulog.reader.scanFile(io, allocator, inspected.path, inspected.limits, inspected.identity, &e, d);
    defer rebuilt.deinit();
    inline for (.{ types.Kind.sticks, types.Kind.airspeed }) |kind| {
        const instance = if (kind == .sticks) selection.sticks else selection.airspeed;
        if (instance) |id| {
            d.setTopic(topicName(kind), id);
            var found = false;
            for (rebuilt.topics.items) |topic| {
                if (topic.multi_id == id and std.mem.eql(u8, topic.name, topicName(kind))) {
                    try profile(kind, &rebuilt, topic.schema_id orelse return error.MissingTopicSchema, d);
                    found = true;
                    break;
                }
            }
            if (!found) return error.SelectedTopicMissing;
        }
    }
    var result: Candidate = .{};
    errdefer result.deinit(allocator);
    if (selection.sticks != null) result.sticks = try stream(types.Sticks, allocator, &e.sticks, inspected.path);
    if (selection.airspeed != null) result.airspeed = try stream(f32, allocator, &e.airspeed, inspected.path);
    if (result.sticks) |s| try s.validate();
    if (result.airspeed) |s| try s.validate();
    return result;
}
