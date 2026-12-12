const std = @import("std");
const ulog = @import("../../ulog.zig");
const types = @import("../types.zig");

pub const Selection = struct { sticks: ?u8 = null, airspeed: ?u8 = null, attitude: ?u8 = null, altitude: ?u8 = null, position: ?u8 = null, ground_speed: ?u8 = null, battery: ?u8 = null, flight_mode: ?u8 = null, vibration: ?u8 = null };
pub const Candidate = types.Sources;
pub fn topicName(comptime kind: types.Kind) []const u8 {
    return switch (kind) {
        .sticks => "manual_control_setpoint",
        .airspeed => "airspeed_validated",
        .attitude => "vehicle_attitude",
        .altitude => "vehicle_global_position",
        .position => "vehicle_global_position",
        .ground_speed => "vehicle_local_position",
        .battery => "battery_status",
        .flight_mode => "vehicle_status",
        .vibration => "vehicle_imu_status",
    };
}
fn names(comptime kind: types.Kind) []const []const u8 {
    return switch (kind) {
        .sticks => &.{ "roll", "pitch", "yaw", "throttle" },
        .airspeed => &.{"indicated_airspeed_m_s"},
        .vibration => &.{"accel_vibration_metric"},
        .altitude => &.{"alt"},
        .position => &.{},
        .ground_speed => &.{ "vx", "vy" },
        .battery => &.{ "voltage_v", "current_a", "remaining" },
        .attitude, .flight_mode => &.{},
    };
}
fn validity(comptime kind: types.Kind) ?[]const u8 {
    return switch (kind) {
        .sticks => "valid",
        .airspeed => "airspeed_sensor_measurement_valid",
        .ground_speed => "v_xy_valid",
        .battery => "connected",
        else => null,
    };
}
fn profile(comptime kind: types.Kind, c: *ulog.Catalog, id: usize, d: *ulog.Diagnostic) !void {
    _ = try ulog.schema.requireField(c, id, "timestamp", .uint64_t, d);
    if (validity(kind)) |name| {
        d.setField(name);
        const field = ulog.schema.findField(c, id, name) catch |err| switch (err) {
            error.MissingField => null,
            else => return err,
        };
        if (field) |f| {
            if (f.primitive != .bool or f.array != null) return error.WrongFieldType;
        } else if (kind == .airspeed) {
            // Newer PX4 replaced the airspeed validity bool with the
            // airspeed_source enum (SOURCE_DISABLED = -1).
            _ = try ulog.schema.requireField(c, id, "airspeed_source", .int8_t, d);
        } else {
            return error.MissingField;
        }
    }
    for (names(kind)) |name| _ = try ulog.schema.requireField(c, id, name, .float, d);
    if (kind == .position) {
        inline for (.{ "lat", "lon" }) |name| {
            d.setField(name);
            const field = try ulog.schema.findField(c, id, name);
            if (field.array != null or (field.primitive != .int32_t and field.primitive != .int64_t and field.primitive != .double and field.primitive != .float)) return error.WrongFieldType;
        }
    }
    if (kind == .attitude) {
        d.setField("q");
        const q = try ulog.schema.findField(c, id, "q");
        if (q.primitive != .float or q.array != 4) return error.WrongFieldType;
    }
    if (kind == .flight_mode) {
        _ = try ulog.schema.requireField(c, id, "nav_state", .uint8_t, d);
        _ = try ulog.schema.requireField(c, id, "arming_state", .uint8_t, d);
    }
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
        inline for (types.kinds) |kind| {
            if (compatible(kind, c, i)) @field(result, @tagName(kind)) = 0;
        }
    }
    return result;
}
const Extractor = struct {
    allocator: std.mem.Allocator,
    selection: Selection,
    limits: ulog.Limits,
    sticks: std.ArrayList(types.Sample(types.Sticks)) = .empty,
    airspeed: std.ArrayList(types.Sample(f32)) = .empty,
    attitude: std.ArrayList(types.Sample(types.Attitude)) = .empty,
    altitude: std.ArrayList(types.Sample(types.Altitude)) = .empty,
    position: std.ArrayList(types.Sample(types.Position)) = .empty,
    ground_speed: std.ArrayList(types.Sample(f32)) = .empty,
    battery: std.ArrayList(types.Sample(types.Battery)) = .empty,
    flight_mode: std.ArrayList(types.Sample(types.FlightMode)) = .empty,
    vibration: std.ArrayList(types.Sample(f32)) = .empty,
    /// Altitude references for `Altitude.relative_m`, collected only while
    /// altitude is selected: valid home altitudes, then arming altitudes.
    homes: std.ArrayList(Reference) = .empty,
    arm_times: std.ArrayList(u64) = .empty,
    last_arming: u8 = 0,
    bytes: usize = 0,

    fn references(self: *@This(), c: *ulog.Catalog, topic: ulog.types.Topic, payload: []const u8) !void {
        if (self.selection.altitude == null or topic.multi_id != 0) return;
        const id = topic.schema_id orelse return;
        const is_home = std.mem.eql(u8, topic.name, "home_position");
        if (!is_home and !std.mem.eql(u8, topic.name, "vehicle_status")) return;
        // Optional topics: a schema that does not fit is ignored, never an error.
        const time_field = ulog.schema.findField(c, id, "timestamp") catch return;
        if (time_field.primitive != .uint64_t or time_field.array != null) return;
        ulog.decode.validatePayload(ulog.schema.resolveLayout(c, id) catch return, payload) catch return;
        const time = ulog.decode.timestamp(payload, time_field) catch return;
        if (self.homes.items.len + self.arm_times.items.len >= self.limits.samples) return error.TooManySamples;
        if (is_home) {
            const alt = ulog.schema.findField(c, id, "alt") catch return;
            const valid = ulog.schema.findField(c, id, "valid_alt") catch return;
            if (alt.primitive != .float or alt.array != null or valid.primitive != .bool or valid.array != null) return;
            const value = ulog.decode.float(payload, alt) catch return;
            if (!(ulog.decode.boolean(payload, valid) catch return) or !std.math.isFinite(value)) return;
            try self.homes.append(self.allocator, .{ .timestamp_us = time, .amsl_m = value });
        } else {
            const field = ulog.schema.findField(c, id, "arming_state") catch return;
            if (field.primitive != .uint8_t or field.array != null) return;
            const state = ulog.decode.integer(u8, payload, field.offset) catch return;
            if (state == 2 and self.last_arming != 2) try self.arm_times.append(self.allocator, time);
            self.last_arming = state;
        }
    }

    pub fn data(self: *@This(), c: *ulog.Catalog, topic_id: usize, payload: []const u8, d: *ulog.Diagnostic) !void {
        const topic = c.topics.items[topic_id];
        try self.references(c, topic, payload);
        inline for (types.kinds) |kind| {
            const instance = @field(self.selection, @tagName(kind));
            if (instance != null and instance.? == topic.multi_id and std.mem.eql(u8, topic.name, topicName(kind))) {
                const id = topic.schema_id orelse return error.MissingTopicSchema;
                try profile(kind, c, id, d);
                try ulog.decode.validatePayload(try ulog.schema.resolveLayout(c, id), payload);
                d.setField("timestamp");
                const time = try ulog.decode.timestamp(payload, try ulog.schema.findField(c, id, "timestamp"));
                const list = &@field(self, @tagName(kind));
                if (list.items.len > 0 and time < list.items[list.items.len - 1].timestamp_us) return error.DecreasingTimestamp;
                var valid = true;
                if (validity(kind)) |name| {
                    const field = ulog.schema.findField(c, id, name) catch |err| switch (err) {
                        error.MissingField => null,
                        else => return err,
                    };
                    if (field) |f| {
                        d.setField(name);
                        valid = try ulog.decode.boolean(payload, f);
                    } else {
                        d.setField("airspeed_source");
                        const source = try ulog.schema.findField(c, id, "airspeed_source");
                        valid = try ulog.decode.integer(i8, payload, source.offset) >= 0;
                    }
                }
                var values: [4]f32 = @splat(0);
                for (names(kind), 0..) |name, i| {
                    d.setField(name);
                    values[i] = try ulog.decode.float(payload, try ulog.schema.findField(c, id, name));
                    if (!std.math.isFinite(values[i])) valid = false;
                    if (kind == .sticks and std.math.isFinite(values[i]) and @abs(values[i]) > 1.001) return error.AxisOutOfRange;
                }
                const value: types.Value(kind) = switch (kind) {
                    .sticks => .{ .roll = values[0], .pitch = values[1], .yaw = values[2], .throttle = (values[3] + 1) / 2 },
                    .airspeed, .vibration => values[0],
                    .altitude => .{ .amsl_m = values[0] },
                    .position => blk: {
                        const lat = coordinate(c, id, payload, "lat", d) catch null;
                        const lon = coordinate(c, id, payload, "lon", d) catch null;
                        if (lat == null or lon == null) valid = false;
                        break :blk .{ .latitude_deg = lat orelse 0, .longitude_deg = lon orelse 0 };
                    },
                    .ground_speed => blk: {
                        const speed = @sqrt(values[0] * values[0] + values[1] * values[1]);
                        if (!std.math.isFinite(speed)) valid = false;
                        break :blk speed;
                    },
                    .battery => blk: {
                        if (values[0] < 0 or values[1] < 0 or values[2] < 0 or values[2] > 1) valid = false;
                        break :blk .{ .voltage_v = values[0], .current_a = values[1], .remaining = values[2] };
                    },
                    .attitude => blk: {
                        d.setField("q");
                        const field = try ulog.schema.findField(c, id, "q");
                        var q: [4]f32 = undefined;
                        for (&q, 0..) |*v, i| v.* = @bitCast(try ulog.decode.integer(u32, payload, field.offset + i * 4));
                        const attitude = quaternion(q);
                        if (attitude == null) valid = false;
                        break :blk attitude orelse .{ .roll = 0, .pitch = 0, .yaw = 0 };
                    },
                    .flight_mode => .{
                        .nav_state = try byte(c, id, payload, "nav_state", d),
                        .arming_state = try byte(c, id, payload, "arming_state", d),
                    },
                };
                if ((kind == .airspeed or kind == .vibration) and std.math.isFinite(values[0]) and values[0] < 0) valid = false;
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
    var any = false;
    inline for (types.kinds) |kind| {
        if (@field(selection, @tagName(kind)) != null) any = true;
    }
    if (!any) return error.NoSelectedStreams;
    var e: Extractor = .{ .allocator = allocator, .selection = selection, .limits = inspected.limits };
    defer inline for (types.kinds) |kind| @field(e, @tagName(kind)).deinit(allocator);
    defer e.homes.deinit(allocator);
    defer e.arm_times.deinit(allocator);
    var rebuilt = try ulog.reader.scanFile(io, allocator, inspected.path, inspected.limits, inspected.identity, &e, d);
    defer rebuilt.deinit();
    inline for (types.kinds) |kind| {
        const instance = @field(selection, @tagName(kind));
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
    if (e.homes.items.len > 0) {
        applyRelative(e.altitude.items, e.homes.items);
    } else if (e.arm_times.items.len > 0) {
        const refs = try allocator.alloc(Reference, e.arm_times.items.len);
        defer allocator.free(refs);
        applyRelative(e.altitude.items, armingReferences(e.altitude.items, e.arm_times.items, refs));
    }
    var result: Candidate = .{};
    errdefer result.deinit(allocator);
    inline for (types.kinds) |kind| {
        if (@field(selection, @tagName(kind)) != null) @field(result, @tagName(kind)) = try stream(types.Value(kind), allocator, &@field(e, @tagName(kind)), inspected.path);
        if (@field(result, @tagName(kind))) |s| try s.validate();
    }
    return result;
}

pub const Reference = struct { timestamp_us: u64, amsl_m: f32 };

/// Sets `relative_m` of every valid altitude sample from the latest reference
/// at or before it (sorted by time); samples before the first stay null.
pub fn applyRelative(samples: []types.Sample(types.Altitude), refs: []const Reference) void {
    var next: usize = 0;
    var current: ?f32 = null;
    for (samples) |*sample| {
        while (next < refs.len and refs[next].timestamp_us <= sample.timestamp_us) : (next += 1) current = refs[next].amsl_m;
        sample.value.relative_m = if (sample.valid) if (current) |ref| sample.value.amsl_m - ref else null else null;
    }
}

/// Fallback without home_position: the altitude at each arming (latest valid
/// sample at or before it, else the first valid one after it). Arms with no
/// valid altitude at all are dropped. Returns the filled prefix of `out`.
pub fn armingReferences(samples: []const types.Sample(types.Altitude), arm_times: []const u64, out: []Reference) []Reference {
    var n: usize = 0;
    var i: usize = 0;
    var last: ?f32 = null;
    for (arm_times) |t| {
        while (i < samples.len and samples[i].timestamp_us <= t) : (i += 1) {
            if (samples[i].valid) last = samples[i].value.amsl_m;
        }
        const alt = last orelse for (samples[i..]) |s| {
            if (s.valid) break s.value.amsl_m;
        } else null;
        if (alt) |a| {
            out[n] = .{ .timestamp_us = t, .amsl_m = a };
            n += 1;
        }
    }
    return out[0..n];
}

fn byte(c: *ulog.Catalog, id: usize, payload: []const u8, name: []const u8, d: *ulog.Diagnostic) !u8 {
    d.setField(name);
    return ulog.decode.integer(u8, payload, (try ulog.schema.findField(c, id, name)).offset);
}

fn coordinate(c: *ulog.Catalog, id: usize, payload: []const u8, name: []const u8, d: *ulog.Diagnostic) !?f64 {
    d.setField(name);
    const field = try ulog.schema.findField(c, id, name);
    const raw: f64 = switch (field.primitive.?) {
        .int32_t => @floatFromInt(try ulog.decode.integer(i32, payload, field.offset)),
        .int64_t => @floatFromInt(try ulog.decode.integer(i64, payload, field.offset)),
        .double => @bitCast(try ulog.decode.integer(u64, payload, field.offset)),
        .float => @as(f64, try ulog.decode.float(payload, field)),
        else => return error.WrongFieldType,
    };
    // PX4 publishes integer GPS coordinates in 1e-7 degrees; accept floating
    // schemas as already being in degrees.
    const value = if (field.primitive == .int32_t or field.primitive == .int64_t) raw / 10_000_000.0 else raw;
    return if (std.math.isFinite(value)) value else null;
}

fn quaternion(input: [4]f32) ?types.Attitude {
    var norm: f32 = 0;
    for (input) |v| {
        if (!std.math.isFinite(v)) return null;
        norm += v * v;
    }
    if (!std.math.isFinite(norm) or norm < 0.000001 or @abs(norm - 1) > 0.01) return null;
    const scale = @sqrt(norm);
    const w = input[0] / scale;
    const x = input[1] / scale;
    const y = input[2] / scale;
    const z = input[3] / scale;
    return .{
        .roll = std.math.atan2(2 * (w * x + y * z), 1 - 2 * (x * x + y * y)),
        .pitch = std.math.asin(std.math.clamp(2 * (w * y - z * x), -1, 1)),
        .yaw = std.math.atan2(2 * (w * z + x * y), 1 - 2 * (y * y + z * z)),
    };
}
