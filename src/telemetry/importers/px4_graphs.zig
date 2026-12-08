//! Flight Review time-series families. Optional fields are discovered from the
//! log schema; absence is not a failed overlay import. Every IMU/topic instance
//! is preserved, including primitive arrays and nested ESC/setpoint structures.
const std = @import("std");
const ulog = @import("../../ulog.zig");
const graphs = @import("../graphs.zig");
const types = @import("../types.zig");
const Group = graphs.Group;
const deg: f32 = 180.0 / std.math.pi;
const Transform = enum { scalar, roll, pitch, yaw, norm2, norm3, latency, delta, bit };
const Rule = struct {
    group: Group,
    topic: []const u8,
    fields: []const []const u8,
    scale: f32 = 1,
    transform: Transform = .scalar,
    step: bool = false,
};
const rules = [_]Rule{
    .{ .group = .altitude, .topic = "vehicle_gps_position", .fields = &.{"altitude_msl_m"} },
    .{ .group = .altitude, .topic = "vehicle_gps_position", .fields = &.{"alt"}, .scale = 0.001 },
    .{ .group = .altitude, .topic = "vehicle_air_data", .fields = &.{"baro_alt_meter"} },
    .{ .group = .altitude, .topic = "sensor_combined", .fields = &.{"baro_alt_meter"} },
    .{ .group = .altitude, .topic = "vehicle_global_position", .fields = &.{"alt"} },
    .{ .group = .altitude, .topic = "position_setpoint_triplet", .fields = &.{"current.alt"}, .step = true },
    .{ .group = .roll, .topic = "vehicle_attitude", .fields = &.{"q"}, .transform = .roll },
    .{ .group = .pitch, .topic = "vehicle_attitude", .fields = &.{"q"}, .transform = .pitch },
    .{ .group = .yaw, .topic = "vehicle_attitude", .fields = &.{"q"}, .transform = .yaw },
    .{ .group = .roll, .topic = "vehicle_attitude_groundtruth", .fields = &.{"q"}, .transform = .roll },
    .{ .group = .pitch, .topic = "vehicle_attitude_groundtruth", .fields = &.{"q"}, .transform = .pitch },
    .{ .group = .yaw, .topic = "vehicle_attitude_groundtruth", .fields = &.{"q"}, .transform = .yaw },
    .{ .group = .roll, .topic = "vehicle_attitude_setpoint", .fields = &.{"roll_body"}, .scale = deg, .step = true },
    .{ .group = .pitch, .topic = "vehicle_attitude_setpoint", .fields = &.{"pitch_body"}, .scale = deg, .step = true },
    .{ .group = .yaw, .topic = "vehicle_attitude_setpoint", .fields = &.{ "yaw_body", "yaw_sp_move_rate" }, .scale = deg, .step = true },
    .{ .group = .roll_rate, .topic = "vehicle_angular_velocity", .fields = &.{"xyz[0]"}, .scale = deg },
    .{ .group = .pitch_rate, .topic = "vehicle_angular_velocity", .fields = &.{"xyz[1]"}, .scale = deg },
    .{ .group = .yaw_rate, .topic = "vehicle_angular_velocity", .fields = &.{"xyz[2]"}, .scale = deg },
    .{ .group = .roll_rate, .topic = "vehicle_angular_velocity_groundtruth", .fields = &.{"xyz[0]"}, .scale = deg },
    .{ .group = .pitch_rate, .topic = "vehicle_angular_velocity_groundtruth", .fields = &.{"xyz[1]"}, .scale = deg },
    .{ .group = .yaw_rate, .topic = "vehicle_angular_velocity_groundtruth", .fields = &.{"xyz[2]"}, .scale = deg },
    .{ .group = .roll_rate, .topic = "vehicle_attitude", .fields = &.{"rollspeed"}, .scale = deg },
    .{ .group = .pitch_rate, .topic = "vehicle_attitude", .fields = &.{"pitchspeed"}, .scale = deg },
    .{ .group = .yaw_rate, .topic = "vehicle_attitude", .fields = &.{"yawspeed"}, .scale = deg },
    .{ .group = .roll_rate, .topic = "vehicle_attitude_groundtruth", .fields = &.{"rollspeed"}, .scale = deg },
    .{ .group = .pitch_rate, .topic = "vehicle_attitude_groundtruth", .fields = &.{"pitchspeed"}, .scale = deg },
    .{ .group = .yaw_rate, .topic = "vehicle_attitude_groundtruth", .fields = &.{"yawspeed"}, .scale = deg },
    .{ .group = .roll_rate, .topic = "vehicle_rates_setpoint", .fields = &.{"roll"}, .scale = deg, .step = true },
    .{ .group = .pitch_rate, .topic = "vehicle_rates_setpoint", .fields = &.{"pitch"}, .scale = deg, .step = true },
    .{ .group = .yaw_rate, .topic = "vehicle_rates_setpoint", .fields = &.{"yaw"}, .scale = deg, .step = true },
    .{ .group = .roll_rate, .topic = "rate_ctrl_status", .fields = &.{"rollspeed_integ"}, .scale = 100 },
    .{ .group = .pitch_rate, .topic = "rate_ctrl_status", .fields = &.{"pitchspeed_integ"}, .scale = 100 },
    .{ .group = .yaw_rate, .topic = "rate_ctrl_status", .fields = &.{"yawspeed_integ"}, .scale = 100 },
    .{ .group = .local_x, .topic = "vehicle_local_position", .fields = &.{"x"} },
    .{ .group = .local_y, .topic = "vehicle_local_position", .fields = &.{"y"} },
    .{ .group = .local_z, .topic = "vehicle_local_position", .fields = &.{"z"} },
    .{ .group = .local_x, .topic = "vehicle_local_position_setpoint", .fields = &.{"x"}, .step = true },
    .{ .group = .local_y, .topic = "vehicle_local_position_setpoint", .fields = &.{"y"}, .step = true },
    .{ .group = .local_z, .topic = "vehicle_local_position_setpoint", .fields = &.{"z"}, .step = true },
    .{ .group = .velocity, .topic = "vehicle_local_position", .fields = &.{ "vx", "vy", "vz" } },
    .{ .group = .velocity, .topic = "vehicle_local_position_setpoint", .fields = &.{ "vx", "vy", "vz" }, .step = true },
    .{ .group = .vision_position, .topic = "vehicle_visual_odometry", .fields = &.{ "position", "x", "y", "z" } },
    .{ .group = .vision_velocity, .topic = "vehicle_visual_odometry", .fields = &.{ "velocity", "vx", "vy", "vz" } },
    .{ .group = .vision_position, .topic = "vehicle_local_position_groundtruth", .fields = &.{ "x", "y", "z" } },
    .{ .group = .vision_velocity, .topic = "vehicle_local_position_groundtruth", .fields = &.{ "vx", "vy", "vz" } },
    .{ .group = .vision_attitude, .topic = "vehicle_visual_odometry", .fields = &.{"q"}, .transform = .roll },
    .{ .group = .vision_attitude, .topic = "vehicle_visual_odometry", .fields = &.{"q"}, .transform = .pitch },
    .{ .group = .vision_attitude, .topic = "vehicle_visual_odometry", .fields = &.{"q"}, .transform = .yaw },
    .{ .group = .vision_rates, .topic = "vehicle_visual_odometry", .fields = &.{ "angular_velocity", "rollspeed", "pitchspeed", "yawspeed" }, .scale = deg },
    .{ .group = .vision_latency, .topic = "vehicle_visual_odometry", .fields = &.{"timestamp_sample"}, .transform = .latency, .scale = 0.001 },
    .{ .group = .airspeed, .topic = "airspeed_validated", .fields = &.{ "true_airspeed_m_s", "indicated_airspeed_m_s", "true_ground_minus_wind_m_s", "calibraded_airspeed_synth_m_s" } },
    .{ .group = .airspeed, .topic = "airspeed", .fields = &.{"indicated_airspeed_m_s"} },
    .{ .group = .airspeed, .topic = "vehicle_local_position", .fields = &.{"vx"}, .transform = .norm2 },
    .{ .group = .airspeed, .topic = "vehicle_global_position", .fields = &.{"vel_n"}, .transform = .norm2 },
    .{ .group = .airspeed, .topic = "vehicle_gps_position", .fields = &.{"vel_m_s"} },
    .{ .group = .airspeed, .topic = "tecs_status", .fields = &.{ "true_airspeed_sp", "airspeed_sp" }, .step = true },
    .{ .group = .tecs, .topic = "tecs_status", .fields = &.{ "height_rate", "height_rate_setpoint" } },
    .{ .group = .controls, .topic = "manual_control_setpoint", .fields = &.{ "roll", "pitch", "yaw", "throttle", "aux1", "aux2" } },
    .{ .group = .controls, .topic = "manual_control_switches", .fields = &.{ "mode_slot", "kill_switch" }, .step = true },
    .{ .group = .controls, .topic = "rc_channels", .fields = &.{"channels"} },
    .{ .group = .actuators, .topic = "actuator_controls_0", .fields = &.{"control"} },
    .{ .group = .actuators, .topic = "actuator_controls_1", .fields = &.{"control"} },
    .{ .group = .actuators, .topic = "vehicle_torque_setpoint", .fields = &.{"xyz"} },
    .{ .group = .actuators, .topic = "vehicle_thrust_setpoint", .fields = &.{"xyz"} },
    .{ .group = .motors, .topic = "actuator_motors", .fields = &.{"control"} },
    .{ .group = .servos, .topic = "actuator_servos", .fields = &.{"control"} },
    .{ .group = .outputs, .topic = "actuator_outputs", .fields = &.{"output"} },
    .{ .group = .rpm, .topic = "esc_status", .fields = &.{"esc.esc_rpm"} },
    .{ .group = .acceleration, .topic = "sensor_combined", .fields = &.{"accelerometer_m_s2"} },
    .{ .group = .vibration, .topic = "vehicle_imu_status", .fields = &.{"accel_vibration_metric"} },
    .{ .group = .gyro, .topic = "sensor_combined", .fields = &.{"gyro_rad"}, .scale = deg },
    .{ .group = .magnetic, .topic = "vehicle_magnetometer", .fields = &.{"magnetometer_ga"} },
    .{ .group = .magnetic, .topic = "sensor_combined", .fields = &.{"magnetometer_ga"} },
    .{ .group = .thrust_magnetic, .topic = "vehicle_magnetometer", .fields = &.{"magnetometer_ga"}, .transform = .norm3 },
    .{ .group = .thrust_magnetic, .topic = "sensor_combined", .fields = &.{"magnetometer_ga"}, .transform = .norm3 },
    .{ .group = .thrust_magnetic, .topic = "vehicle_thrust_setpoint", .fields = &.{"xyz"}, .transform = .norm3 },
    .{ .group = .thrust_magnetic, .topic = "actuator_controls_0", .fields = &.{"control[3]"} },
    .{ .group = .distance, .topic = "distance_sensor", .fields = &.{ "current_distance", "variance" } },
    .{ .group = .distance, .topic = "vehicle_local_position", .fields = &.{ "dist_bottom", "dist_bottom_valid" } },
    .{ .group = .gps_uncertainty, .topic = "vehicle_gps_position", .fields = &.{ "eph", "epv", "hdop", "vdop", "s_variance_m_s", "satellites_used", "fix_type" } },
    .{ .group = .gps_noise, .topic = "vehicle_gps_position", .fields = &.{ "noise_per_ms", "jamming_indicator" } },
    .{ .group = .power, .topic = "battery_status", .fields = &.{ "voltage_v", "current_a", "ocv_estimate" } },
    .{ .group = .power, .topic = "battery_status", .fields = &.{"discharged_mah"}, .scale = 0.01 },
    .{ .group = .power, .topic = "battery_status", .fields = &.{"remaining"}, .scale = 10 },
    .{ .group = .power, .topic = "battery_status", .fields = &.{"internal_resistance_estimate"}, .scale = 1000 },
    .{ .group = .power, .topic = "system_power", .fields = &.{ "voltage5v_v", "sensors3v3", "voltage5V_v", "voltage3V3_v", "voltage3v3_v" } },
    .{ .group = .temperature, .topic = "sensor_baro", .fields = &.{"temperature"} },
    .{ .group = .temperature, .topic = "sensor_accel", .fields = &.{"temperature"} },
    .{ .group = .temperature, .topic = "airspeed", .fields = &.{"air_temperature_celsius"} },
    .{ .group = .temperature, .topic = "battery_status", .fields = &.{"temperature"} },
    .{ .group = .temperature, .topic = "esc_status", .fields = &.{"esc.esc_temperature"} },
    .{ .group = .estimator, .topic = "estimator_status", .fields = &.{ "health_flags", "timeout_flags", "innovation_check_flags" }, .transform = .bit, .step = true },
    .{ .group = .failsafe, .topic = "vehicle_status", .fields = &.{ "failsafe", "failsafe_and_user_took_over" }, .step = true },
    .{ .group = .failsafe, .topic = "failsafe_flags", .fields = &.{"*"}, .step = true },
    .{ .group = .cpu, .topic = "cpuload", .fields = &.{ "ram_usage", "load" } },
    .{ .group = .sampling, .topic = "sensor_combined", .fields = &.{"timestamp"}, .transform = .delta },
    .{ .group = .sampling, .topic = "sensor_accel_fifo", .fields = &.{"timestamp"}, .transform = .delta },
    .{ .group = .sampling, .topic = "sensor_gyro_fifo", .fields = &.{"timestamp"}, .transform = .delta },
    .{ .group = .sampling, .topic = "estimator_status", .fields = &.{"time_slip"}, .scale = 1e6 },
};

const Binding = struct {
    topic: usize,
    series: usize,
    primitive: ulog.types.Primitive,
    offset: usize,
    other: usize = 0,
    transform: Transform,
    scale: f32,
    bit: u6 = 0,
    previous: ?u64 = null,
    fifo: bool = false,
};

fn number(payload: []const u8, primitive: ulog.types.Primitive, offset: usize) !f64 {
    return switch (primitive) {
        .float => @as(f32, @bitCast(try ulog.decode.integer(u32, payload, offset))),
        .double => @bitCast(try ulog.decode.integer(u64, payload, offset)),
        .int8_t => @floatFromInt(try ulog.decode.integer(i8, payload, offset)),
        .uint8_t, .char => @floatFromInt(try ulog.decode.integer(u8, payload, offset)),
        .bool => blk: {
            const n = try ulog.decode.integer(u8, payload, offset);
            if (n > 1) return error.InvalidValidityFlag;
            break :blk @floatFromInt(n);
        },
        .int16_t => @floatFromInt(try ulog.decode.integer(i16, payload, offset)),
        .uint16_t => @floatFromInt(try ulog.decode.integer(u16, payload, offset)),
        .int32_t => @floatFromInt(try ulog.decode.integer(i32, payload, offset)),
        .uint32_t => @floatFromInt(try ulog.decode.integer(u32, payload, offset)),
        .int64_t => @floatFromInt(try ulog.decode.integer(i64, payload, offset)),
        .uint64_t => @floatFromInt(try ulog.decode.integer(u64, payload, offset)),
    };
}

const Extractor = struct {
    a: std.mem.Allocator,
    set: graphs.Set = .{},
    bindings: std.ArrayList(Binding) = .empty,
    limits: ulog.Limits,

    fn add(self: *@This(), c: *ulog.Catalog, topic: usize, rule: Rule, label: []const u8, primitive: ulog.types.Primitive, offset: usize, other: usize, bit: u6) !void {
        if (self.set.series.items.len >= 4096) return error.TooManyGraphSeries;
        const t = c.topics.items[topic];
        const name = try std.fmt.allocPrintSentinel(self.a, "{s}/{d}: {s}{s} (x{d})", .{ t.name, t.multi_id, label, if (rule.transform == .scalar) "" else " / " ++ "derived", rule.scale }, 0);
        errdefer self.a.free(name);
        try self.bindings.append(self.a, .{ .topic = topic, .series = self.set.series.items.len, .primitive = primitive, .offset = offset, .other = other, .transform = rule.transform, .scale = rule.scale, .bit = bit });
        try self.set.series.append(self.a, .{ .group = rule.group, .label = name, .step = rule.step });
    }

    fn append(self: *@This(), binding: *Binding, timestamp: u64, v: f64) !void {
        const list = &self.set.series.items[binding.series].samples;
        if (list.items.len >= self.limits.samples) return error.TooManySamples;
        if (@sizeOf(types.Sample(f32)) > self.limits.sample_bytes -| self.set.sample_bytes) return error.SampleAllocationLimit;
        if (list.items.len > 0 and timestamp < list.items[list.items.len - 1].timestamp_us) return error.DecreasingTimestamp;
        const value: f32 = @floatCast(v);
        try list.append(self.a, .{ .timestamp_us = timestamp, .value = value, .valid = std.math.isFinite(value) });
        self.set.sample_bytes += @sizeOf(types.Sample(f32));
        self.set.origin_us = if (self.set.sample_bytes == @sizeOf(types.Sample(f32))) timestamp else @min(self.set.origin_us, timestamp);
        self.set.end_us = @max(self.set.end_us, timestamp);
    }

    pub fn data(self: *@This(), c: *ulog.Catalog, topic: usize, payload: []const u8, d: *ulog.Diagnostic) !void {
        const id = c.topics.items[topic].schema_id orelse return;
        var timestamp: ?u64 = null;
        for (self.bindings.items) |*binding| {
            if (binding.topic != topic) continue;
            if (timestamp == null) {
                try ulog.decode.validatePayload(try ulog.schema.resolveLayout(c, id), payload);
                timestamp = try ulog.decode.timestamp(payload, try ulog.schema.findField(c, id, "timestamp"));
            }
            d.setField(self.set.series.items[binding.series].label);
            if (binding.fifo) {
                const count_field = try ulog.schema.findField(c, id, "samples");
                const count = try ulog.decode.integer(u8, payload, count_field.offset);
                const start = try ulog.decode.timestamp(payload, try ulog.schema.findField(c, id, "timestamp_sample"));
                const dt = try ulog.decode.float(payload, try ulog.schema.findField(c, id, "dt"));
                const scale = try ulog.decode.float(payload, try ulog.schema.findField(c, id, "scale"));
                if (count > binding.other or !std.math.isFinite(dt) or dt <= 0 or dt > 1e6 or !std.math.isFinite(scale)) return error.InvalidFifoMetadata;
                for (0..count) |i| {
                    const delta: u64 = @intFromFloat(@round(@as(f64, dt) * @as(f64, @floatFromInt(i))));
                    const t = try std.math.add(u64, start, delta);
                    try self.append(binding, t, (try number(payload, .int16_t, binding.offset + i * 2)) * scale * binding.scale);
                }
                continue;
            }
            var v = try number(payload, binding.primitive, binding.offset);
            switch (binding.transform) {
                .scalar => {},
                .bit => {
                    const n = try ulog.decode.integer(u32, payload, binding.offset);
                    v = @floatFromInt((n >> @as(u5, @intCast(binding.bit))) & 1);
                },
                .delta => {
                    if (binding.previous) |previous| {
                        if (timestamp.? < previous) return error.DecreasingTimestamp;
                        v = @as(f64, @floatFromInt(timestamp.? - previous));
                    } else {
                        binding.previous = timestamp;
                        continue;
                    }
                    binding.previous = timestamp;
                },
                .latency => {
                    const sample_time = try ulog.decode.integer(u64, payload, binding.offset);
                    v = if (timestamp.? >= sample_time) @floatFromInt(timestamp.? - sample_time) else std.math.nan(f64);
                },
                .norm2, .norm3 => {
                    const y = try number(payload, binding.primitive, binding.other);
                    var sum = v * v + y * y;
                    if (binding.transform == .norm3) {
                        const z = try number(payload, binding.primitive, binding.other + binding.primitive.width());
                        sum += z * z;
                    }
                    v = @sqrt(sum);
                },
                .roll, .pitch, .yaw => {
                    var q: [4]f64 = undefined;
                    var norm: f64 = 0;
                    for (&q, 0..) |*component, i| {
                        component.* = try number(payload, .float, binding.offset + i * 4);
                        norm += component.* * component.*;
                    }
                    if (!std.math.isFinite(norm) or @abs(norm - 1) > 0.01) {
                        v = std.math.nan(f64);
                    } else {
                        for (&q) |*component| component.* /= @sqrt(norm);
                        v = switch (binding.transform) {
                            .roll => std.math.atan2(2 * (q[0] * q[1] + q[2] * q[3]), 1 - 2 * (q[1] * q[1] + q[2] * q[2])),
                            .pitch => std.math.asin(std.math.clamp(2 * (q[0] * q[2] - q[3] * q[1]), -1, 1)),
                            else => std.math.atan2(2 * (q[0] * q[3] + q[1] * q[2]), 1 - 2 * (q[2] * q[2] + q[3] * q[3])),
                        };
                        v *= deg;
                    }
                },
            }
            try self.append(binding, timestamp.?, v * binding.scale);
        }
    }
};

// Flatten nested layouts into labels while retaining byte offsets. Match array
// roots (all elements), explicit indices, or nested paths with implicit arrays.
fn matches(path: []const u8, wanted: []const u8) bool {
    if (std.mem.eql(u8, wanted, "*")) return !std.mem.eql(u8, path, "timestamp") and !std.mem.startsWith(u8, path, "mode_req_");
    if (std.mem.eql(u8, path, wanted)) return true;
    var clean: [256]u8 = undefined;
    var n: usize = 0;
    var in_index = false;
    for (path) |ch| {
        if (ch == '[') {
            in_index = true;
            continue;
        }
        if (ch == ']') {
            in_index = false;
            continue;
        }
        if (!in_index) {
            if (n == clean.len) return false;
            clean[n] = ch;
            n += 1;
        }
    }
    return std.mem.eql(u8, clean[0..n], wanted);
}

fn discover(e: *Extractor, c: *ulog.Catalog, topic: usize, id: usize, base: usize, prefix: []const u8, rule: Rule, depth: usize) anyerror!void {
    if (depth > c.limits.nesting) return error.NestingLimit;
    _ = try ulog.schema.resolveLayout(c, id);
    for (c.schemas.items[id].fields) |field| {
        if (std.mem.startsWith(u8, field.name, "_padding")) continue;
        const width = if (field.primitive) |p| p.width() else (try ulog.schema.resolveLayout(c, c.schemaId(field.type_name).?)).size;
        for (0..(field.array orelse 1)) |index| {
            var buf: [256]u8 = undefined;
            const path = if (field.array != null)
                try std.fmt.bufPrint(&buf, "{s}{s}{s}[{d}]", .{ prefix, if (prefix.len == 0) "" else ".", field.name, index })
            else
                try std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ prefix, if (prefix.len == 0) "" else ".", field.name });
            const offset = base + field.offset + index * width;
            if (field.primitive) |primitive| {
                for (rule.fields) |wanted| {
                    if (!matches(path, wanted)) continue;
                    if (rule.transform == .roll or rule.transform == .pitch or rule.transform == .yaw) {
                        if (primitive != .float or field.array != 4 or index != 0) continue;
                        try e.add(c, topic, rule, @tagName(rule.transform), primitive, offset, 0, 0);
                    } else if (rule.transform == .norm2 or rule.transform == .norm3) {
                        var other = offset + width;
                        if (field.array) |length| {
                            if (index != 0 or length < (if (rule.transform == .norm3) @as(usize, 3) else 2)) continue;
                        } else {
                            const name = if (std.mem.eql(u8, field.name, "vx")) "vy" else "vel_e";
                            const f = ulog.schema.findField(c, id, name) catch continue;
                            if (f.primitive != primitive or f.array != null) continue;
                            other = base + f.offset;
                        }
                        try e.add(c, topic, rule, "vector magnitude", primitive, offset, other, 0);
                    } else if (rule.transform == .bit) {
                        if (primitive != .uint32_t) continue;
                        for (0..32) |bit| {
                            var label: [280]u8 = undefined;
                            try e.add(c, topic, rule, try std.fmt.bufPrint(&label, "{s} bit {d}", .{ path, bit }), primitive, offset, 0, @intCast(bit));
                        }
                    } else {
                        if ((rule.transform == .delta or rule.transform == .latency) and primitive != .uint64_t) continue;
                        try e.add(c, topic, rule, path, primitive, offset, 0, 0);
                    }
                }
            } else try discover(e, c, topic, c.schemaId(field.type_name).?, offset, path, rule, depth + 1);
        }
    }
}

pub fn extract(io: std.Io, a: std.mem.Allocator, catalog: *ulog.Catalog, d: *ulog.Diagnostic) !graphs.Set {
    var e: Extractor = .{ .a = a, .limits = catalog.limits };
    errdefer e.set.deinit(a);
    defer e.bindings.deinit(a);
    for (catalog.topics.items, 0..) |topic, i| {
        if (topic.records == 0 or topic.layout_failure != null) continue;
        const id = topic.schema_id orelse continue;
        const timestamp = ulog.schema.findField(catalog, id, "timestamp") catch continue;
        if (timestamp.primitive != .uint64_t or timestamp.array != null) continue;
        if (std.mem.eql(u8, topic.name, "sensor_accel_fifo") or std.mem.eql(u8, topic.name, "sensor_gyro_fifo")) {
            const gyro = std.mem.eql(u8, topic.name, "sensor_gyro_fifo");
            const start = ulog.schema.findField(catalog, id, "timestamp_sample") catch continue;
            const dt = ulog.schema.findField(catalog, id, "dt") catch continue;
            const scale = ulog.schema.findField(catalog, id, "scale") catch continue;
            const samples = ulog.schema.findField(catalog, id, "samples") catch continue;
            if (start.primitive != .uint64_t or start.array != null or dt.primitive != .float or dt.array != null or scale.primitive != .float or scale.array != null or samples.primitive != .uint8_t or samples.array != null) continue;
            for ([_][]const u8{ "x", "y", "z" }) |axis| {
                const field = ulog.schema.findField(catalog, id, axis) catch continue;
                if (field.primitive != .int16_t or field.array == null) continue;
                try e.add(catalog, i, .{ .group = if (gyro) .fifo_gyro else .fifo_accel, .topic = topic.name, .fields = &.{}, .scale = if (gyro) deg else 1 }, axis, .int16_t, field.offset, field.array.?, 0);
                e.bindings.items[e.bindings.items.len - 1].fifo = true;
            }
        }
        for (rules) |rule| if (std.mem.eql(u8, rule.topic, topic.name)) {
            try discover(&e, catalog, i, id, 0, "", rule, 0);
        };
    }
    if (e.bindings.items.len > 0) {
        var rebuilt = try ulog.reader.scanFile(io, a, catalog.path, catalog.limits, catalog.identity, &e, d);
        rebuilt.deinit();
    }
    return e.set;
}

test "nested and indexed field matching" {
    try std.testing.expect(matches("esc[2].esc_rpm", "esc.esc_rpm"));
    try std.testing.expect(matches("xyz[1]", "xyz"));
    try std.testing.expect(!matches("xyz[1]", "xyz[0]"));
    try std.testing.expect(!matches("timestamp", "*"));
}
