const std = @import("std");
const ulog = @import("ulog.zig");
const px4 = @import("telemetry/importers/px4_ulog.zig");

fn extendedExtraction(a: std.mem.Allocator, path: []const u8) !void {
    var d: ulog.Diagnostic = .{};
    var catalog = try ulog.inspect(std.testing.io, a, path, .{}, &d);
    defer catalog.deinit();
    const selection = px4.defaults(&catalog);
    try std.testing.expectEqual(@as(?u8, 0), selection.attitude);
    try std.testing.expectEqual(@as(?u8, 0), selection.altitude);
    try std.testing.expectEqual(@as(?u8, 0), selection.ground_speed);
    try std.testing.expectEqual(@as(?u8, 0), selection.battery);
    try std.testing.expectEqual(@as(?u8, 0), selection.flight_mode);
    try std.testing.expectEqual(@as(?u8, 0), selection.vibration);
    var candidate = try px4.extract(std.testing.io, a, &catalog, selection, &d);
    defer candidate.deinit(a);
    const types = @import("telemetry/types.zig");
    try std.testing.expectApproxEqAbs(@as(f32, std.math.pi / 2.0), candidate.attitude.?.samples[0].value.yaw, 0.00001);
    try std.testing.expect(!candidate.attitude.?.samples[1].valid);
    try std.testing.expectEqual(@as(f32, -10), candidate.altitude.?.samples[0].value.amsl_m);
    // Relative to the home altitude (-12 m from 1.5 s on); null before it.
    try std.testing.expectEqual(@as(?f32, null), candidate.altitude.?.samples[0].value.relative_m);
    try std.testing.expectEqual(@as(?f32, 2), candidate.altitude.?.samples[1].value.relative_m);
    try std.testing.expectEqual(@as(f32, 5), candidate.ground_speed.?.samples[0].value);
    try std.testing.expect(!candidate.ground_speed.?.samples[1].valid);
    try std.testing.expectEqual(@as(f32, 0.75), candidate.battery.?.samples[0].value.remaining);
    try std.testing.expect(!candidate.battery.?.samples[1].valid);
    try std.testing.expectEqual(@as(u8, 14), candidate.flight_mode.?.samples[0].value.nav_state);
    try std.testing.expectEqual(@as(f32, 6), candidate.vibration.?.samples[0].value);
    try std.testing.expect(!candidate.vibration.?.samples[1].valid);
    var session: @import("telemetry/session.zig") = .{ .allocator = a };
    defer session.deinit();
    try session.replaceSources(candidate);
    candidate = .{};
    try std.testing.expectEqual(@as(u64, 1000000), session.origin_us);
    try std.testing.expectEqual(@as(f32, 5), session.snapshot(0).ground_speed.available);
    try std.testing.expectEqual(types.Reason.invalid_sample, session.snapshot(1).battery.unavailable);
    try std.testing.expectEqual(types.Reason.stale_sample, session.snapshot(0.6).altitude.unavailable);
    try std.testing.expectEqual(types.Reason.no_video_position, session.snapshot(null).flight_mode.unavailable);
    session.offset_seconds = 1;
    try std.testing.expectEqual(types.Reason.invalid_sample, session.snapshot(0).attitude.unavailable);
}

fn graphExtraction(a: std.mem.Allocator, path: []const u8) !void {
    var d: ulog.Diagnostic = .{};
    var catalog = try ulog.inspect(std.testing.io, a, path, .{}, &d);
    defer catalog.deinit();
    var set = try @import("telemetry/importers/px4_graphs.zig").extract(std.testing.io, a, &catalog, &d);
    defer set.deinit(a);
    try std.testing.expectEqual(@as(usize, 3), set.count(.roll) + set.count(.pitch) + set.count(.yaw));
    try std.testing.expectEqual(@as(usize, 1), set.count(.vibration));
    try std.testing.expectEqual(@as(usize, 3), set.count(.power));
    try std.testing.expectEqual(@as(u64, 1000000), set.origin_us);
    var saw_invalid = false;
    for (set.series.items) |s| {
        if (s.group == .yaw) try std.testing.expectApproxEqAbs(@as(f32, 90), s.samples.items[0].value, 0.001);
        if (s.group == .vibration) saw_invalid = !s.samples.items[1].valid;
    }
    try std.testing.expect(saw_invalid);
}

test "extended ULog overlay profiles normalize values retain invalid data and clean up allocation failures" {
    var f = try Fixture.init(1);
    defer f.deinit();
    try f.record('F', "vehicle_attitude:float[4] q;uint64_t timestamp;");
    try f.record('F', "vehicle_global_position:uint64_t timestamp;float alt;");
    try f.record('F', "vehicle_local_position:uint64_t timestamp;float vx;float vy;bool v_xy_valid;");
    try f.record('F', "battery_status:uint64_t timestamp;float voltage_v;float current_a;float remaining;bool connected;");
    try f.record('F', "vehicle_status:uint64_t timestamp;uint8_t nav_state;uint8_t arming_state;");
    try f.record('F', "vehicle_imu_status:uint64_t timestamp;float accel_vibration_metric;");
    try f.record('F', "home_position:uint64_t timestamp;float alt;bool valid_alt;");
    inline for (.{ "vehicle_attitude", "vehicle_global_position", "vehicle_local_position", "battery_status", "vehicle_status" }, 0..) |name, i| try f.subscription(@intCast(i), 0, name);
    var attitude: [24]u8 = @splat(0);
    std.mem.writeInt(u32, attitude[0..4], @bitCast(@as(f32, @sqrt(0.5))), .little);
    std.mem.writeInt(u32, attitude[12..16], @bitCast(@as(f32, @sqrt(0.5))), .little);
    std.mem.writeInt(u64, attitude[16..24], 1000000, .little);
    try f.sample(0, &attitude);
    @memset(attitude[0..16], 0);
    std.mem.writeInt(u64, attitude[16..24], 2000000, .little);
    try f.sample(0, &attitude);
    var altitude: [12]u8 = @splat(0);
    std.mem.writeInt(u64, altitude[0..8], 1000000, .little);
    std.mem.writeInt(u32, altitude[8..12], @bitCast(@as(f32, -10)), .little);
    try f.sample(1, &altitude);
    std.mem.writeInt(u64, altitude[0..8], 2000000, .little);
    try f.sample(1, &altitude);
    var speed: [17]u8 = @splat(0);
    std.mem.writeInt(u64, speed[0..8], 1000000, .little);
    std.mem.writeInt(u32, speed[8..12], @bitCast(@as(f32, 3)), .little);
    std.mem.writeInt(u32, speed[12..16], @bitCast(@as(f32, 4)), .little);
    speed[16] = 1;
    try f.sample(2, &speed);
    std.mem.writeInt(u64, speed[0..8], 2000000, .little);
    speed[16] = 0;
    try f.sample(2, &speed);
    var battery: [21]u8 = @splat(0);
    std.mem.writeInt(u64, battery[0..8], 1000000, .little);
    std.mem.writeInt(u32, battery[8..12], @bitCast(@as(f32, 12)), .little);
    std.mem.writeInt(u32, battery[12..16], @bitCast(@as(f32, 4)), .little);
    std.mem.writeInt(u32, battery[16..20], @bitCast(@as(f32, 0.75)), .little);
    battery[20] = 1;
    try f.sample(3, &battery);
    std.mem.writeInt(u64, battery[0..8], 2000000, .little);
    std.mem.writeInt(u32, battery[16..20], @bitCast(@as(f32, -1)), .little);
    try f.sample(3, &battery);
    var mode: [10]u8 = @splat(0);
    std.mem.writeInt(u64, mode[0..8], 1000000, .little);
    mode[8] = 14;
    mode[9] = 2;
    try f.sample(4, &mode);
    try f.subscription(5, 0, "vehicle_imu_status");
    var vibration: [12]u8 = @splat(0);
    std.mem.writeInt(u64, vibration[0..8], 1000000, .little);
    std.mem.writeInt(u32, vibration[8..12], @bitCast(@as(f32, 6)), .little);
    try f.sample(5, &vibration);
    std.mem.writeInt(u64, vibration[0..8], 2000000, .little);
    std.mem.writeInt(u32, vibration[8..12], @bitCast(std.math.nan(f32)), .little);
    try f.sample(5, &vibration);
    try f.subscription(6, 0, "home_position");
    var home: [13]u8 = @splat(0);
    std.mem.writeInt(u64, home[0..8], 1500000, .little);
    std.mem.writeInt(u32, home[8..12], @bitCast(@as(f32, -12)), .little);
    home[12] = 1;
    try f.sample(6, &home);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "extended.ulg", .data = f.bytes.items });
    const path = try tmp.dir.realPathFileAlloc(std.testing.io, "extended.ulg", Fixture.a);
    defer Fixture.a.free(path);
    try extendedExtraction(Fixture.a, path);
    try std.testing.checkAllAllocationFailures(Fixture.a, extendedExtraction, .{path});
    try graphExtraction(Fixture.a, path);
    try std.testing.checkAllAllocationFailures(Fixture.a, graphExtraction, .{path});
}

const Fixture = struct {
    bytes: std.ArrayList(u8) = .empty,
    const a = std.testing.allocator;
    fn init(version: u8) !Fixture {
        var f: Fixture = .{};
        errdefer f.deinit();
        try f.bytes.appendSlice(a, ulog.reader.magic);
        try f.bytes.append(a, version);
        try f.bytes.appendSlice(a, &@as([8]u8, @splat(0)));
        return f;
    }
    fn deinit(f: *Fixture) void {
        f.bytes.deinit(a);
    }
    fn record(f: *Fixture, kind: u8, payload: []const u8) !void {
        var h: [3]u8 = undefined;
        std.mem.writeInt(u16, h[0..2], @intCast(payload.len), .little);
        h[2] = kind;
        try f.bytes.appendSlice(a, &h);
        try f.bytes.appendSlice(a, payload);
    }
    fn subscription(f: *Fixture, id: u16, instance: u8, name: []const u8) !void {
        var b: [512]u8 = undefined;
        b[0] = instance;
        std.mem.writeInt(u16, b[1..3], id, .little);
        @memcpy(b[3..][0..name.len], name);
        try f.record('A', b[0 .. 3 + name.len]);
    }
    fn sample(f: *Fixture, id: u16, bytes: []const u8) !void {
        var b: [512]u8 = undefined;
        std.mem.writeInt(u16, b[0..2], id, .little);
        @memcpy(b[2..][0..bytes.len], bytes);
        try f.record('D', b[0 .. 2 + bytes.len]);
    }
};

test "graph importer expands FIFO clock and nested ESC arrays across instances" {
    var f = try Fixture.init(1);
    defer f.deinit();
    try f.record('F', "sensor_accel_fifo:uint64_t timestamp;uint64_t timestamp_sample;float dt;float scale;uint8_t samples;int16_t[2] x;int16_t[2] y;int16_t[2] z;");
    try f.record('F', "esc_report:int32_t esc_rpm;");
    try f.record('F', "esc_status:uint64_t timestamp;esc_report[2] esc;");
    try f.subscription(1, 1, "sensor_accel_fifo");
    try f.subscription(2, 0, "esc_status");
    var fifo: [37]u8 = @splat(0);
    std.mem.writeInt(u64, fifo[0..8], 1000100, .little);
    std.mem.writeInt(u64, fifo[8..16], 1000000, .little);
    std.mem.writeInt(u32, fifo[16..20], @bitCast(@as(f32, 100)), .little);
    std.mem.writeInt(u32, fifo[20..24], @bitCast(@as(f32, 0.5)), .little);
    fifo[24] = 2;
    std.mem.writeInt(i16, fifo[25..27], -10, .little);
    std.mem.writeInt(i16, fifo[27..29], 20, .little);
    try f.sample(1, &fifo);
    var esc: [16]u8 = @splat(0);
    std.mem.writeInt(u64, esc[0..8], 1000000, .little);
    std.mem.writeInt(i32, esc[8..12], 1000, .little);
    std.mem.writeInt(i32, esc[12..16], 2000, .little);
    try f.sample(2, &esc);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "graphs.ulg", .data = f.bytes.items });
    const path = try tmp.dir.realPathFileAlloc(std.testing.io, "graphs.ulg", Fixture.a);
    defer Fixture.a.free(path);
    var source: @import("telemetry/log_source.zig") = .{};
    defer source.deinit(Fixture.a);
    var session: @import("telemetry/session.zig") = .{ .allocator = Fixture.a };
    defer session.deinit();
    try std.testing.expect(source.inspect(std.testing.io, Fixture.a, path));
    try std.testing.expect(source.importSelected(std.testing.io, &session));
    try std.testing.expectEqual(@as(usize, 3), source.graphs.count(.fifo_accel));
    try std.testing.expectEqual(@as(usize, 2), source.graphs.count(.rpm));
    try std.testing.expectEqual(@as(u64, 1000000), session.origin_us);
    for (source.graphs.series.items) |s| {
        if (s.group == .fifo_accel and std.mem.indexOf(u8, s.label, ": x ") != null) {
            try std.testing.expectEqual(@as(f32, -5), s.samples.items[0].value);
            try std.testing.expectEqual(@as(f32, 10), s.samples.items[1].value);
            try std.testing.expectEqual(@as(u64, 1000100), s.samples.items[1].timestamp_us);
        }
    }
}
fn inspectBytes(a: std.mem.Allocator, bytes: []const u8, limits: ulog.Limits, d: *ulog.Diagnostic) !ulog.Catalog {
    var c = ulog.Catalog.init(a, limits);
    errdefer c.deinit();
    var r = std.Io.Reader.fixed(bytes);
    var noop: ulog.reader.Noop = .{};
    try ulog.reader.scan(&r, &c, &noop, d);
    return c;
}

test "ULog catalog separates schemas subscriptions records instances and removals" {
    var f = try Fixture.init(9);
    defer f.deinit();
    try f.record('F', "nested:uint16_t value;");
    try f.record('F', "other:uint8_t tag;uint64_t timestamp;nested[2] values;");
    try f.subscription(17, 0, "other");
    try f.subscription(19, 2, "other");
    var p: [13]u8 = @splat(0);
    std.mem.writeInt(u64, p[1..9], 9007199254740993, .little);
    try f.sample(17, &p);
    try f.record('R', &.{ 17, 0 });
    try f.subscription(21, 0, "other");
    try f.sample(21, &p);
    try f.record('X', "unknown");
    try f.bytes.appendSlice(Fixture.a, &.{ 10, 0, 'D', 21 });
    var d: ulog.Diagnostic = .{};
    var c = try inspectBytes(Fixture.a, f.bytes.items, .{}, &d);
    defer c.deinit();
    try std.testing.expectEqual(@as(usize, 2), c.schemas.items.len);
    try std.testing.expectEqual(@as(usize, 2), c.topics.items.len);
    try std.testing.expectEqual(@as(u64, 2), c.topics.items[0].records);
    try std.testing.expectEqual(@as(u64, 0), c.topics.items[1].records);
    try std.testing.expectEqual(@as(?u64, 9007199254740993), c.topics.items[0].first_timestamp);
    try std.testing.expectEqual(@as(usize, 2), c.topics.items[0].subscription_ids.items.len);
    try std.testing.expectEqual(@as(usize, 4), c.warnings.items.len);
}

test "ULog header flags framing and orphan failures" {
    var d: ulog.Diagnostic = .{};
    try std.testing.expectError(error.PartialHeader, inspectBytes(Fixture.a, "ULog", .{}, &d));
    try std.testing.expectError(error.InvalidMagic, inspectBytes(Fixture.a, &@as([16]u8, @splat(0)), .{}, &d));
    var f = try Fixture.init(1);
    defer f.deinit();
    var flags: [44]u8 = @splat(0);
    flags[8] = 1;
    try f.record('B', &flags);
    try std.testing.expectError(error.UnsupportedAppendedData, inspectBytes(Fixture.a, f.bytes.items, .{}, &d));
    f.bytes.items[27] = 2;
    try std.testing.expectError(error.UnknownIncompatibility, inspectBytes(Fixture.a, f.bytes.items, .{}, &d));
    f.bytes.items[27] = 0;
    var c = try inspectBytes(Fixture.a, f.bytes.items, .{}, &d);
    c.deinit();
    try f.record('D', &.{ 1, 0 });
    try std.testing.expectError(error.OrphanData, inspectBytes(Fixture.a, f.bytes.items, .{}, &d));
    try std.testing.expectEqual(@as(u64, 63), d.offset);
}

test "ULog lazy layouts forward references nested padding arrays cycles and field shape" {
    var c = ulog.Catalog.init(Fixture.a, .{});
    defer c.deinit();
    try ulog.schema.add(&c, "top:child[2] children;uint64_t timestamp;uint8_t[3] _padding0;");
    try ulog.schema.add(&c, "child:uint8_t value;uint8_t[3] _padding0;");
    const l = try ulog.schema.resolveLayout(&c, 0);
    try std.testing.expectEqual(@as(usize, 19), l.size);
    try std.testing.expectEqual(@as(usize, 16), l.minimum);
    try std.testing.expectEqual(@as(usize, 8), (try ulog.schema.findField(&c, 0, "timestamp")).offset);
    try ulog.decode.validatePayload(l, &@as([16]u8, @splat(0)));
    try std.testing.expectError(error.WrongPayloadLength, ulog.decode.validatePayload(l, &@as([15]u8, @splat(0))));
    try ulog.schema.add(&c, "cycle:cycle value;");
    try std.testing.expectError(error.SchemaCycle, ulog.schema.resolveLayout(&c, 2));
    try ulog.schema.add(&c, "missing:absent value;");
    try std.testing.expectError(error.MissingType, ulog.schema.resolveLayout(&c, 3));
    try std.testing.expectError(error.ConflictingSchema, ulog.schema.add(&c, "child:float value;"));
    try std.testing.expectError(error.DuplicateField, ulog.schema.add(&c, "duplicate:float x;float x;"));
}

fn allocationCatalog(a: std.mem.Allocator, bytes: []const u8) !void {
    var d: ulog.Diagnostic = .{};
    var c = try inspectBytes(a, bytes, .{}, &d);
    defer c.deinit();
}
test "ULog catalog all allocation failures clean up and limits bound warnings" {
    var f = try Fixture.init(1);
    defer f.deinit();
    try f.record('F', "unknown:future_type value;");
    try f.subscription(1, 0, "unknown");
    try f.sample(1, "x");
    try f.sample(1, "y");
    try std.testing.checkAllAllocationFailures(Fixture.a, allocationCatalog, .{f.bytes.items});
    var d: ulog.Diagnostic = .{};
    var c = try inspectBytes(Fixture.a, f.bytes.items, .{ .warnings = 1 }, &d);
    defer c.deinit();
    try std.testing.expectEqual(@as(u64, 2), c.warnings.items[0].occurrences);
    try std.testing.expect(c.suppressed_warnings > 0);
    try std.testing.expectError(error.SchemaLimit, inspectBytes(Fixture.a, f.bytes.items, .{ .schemas = 0 }, &d));
}

test "ULog PX4 compatibility is explicit with no nonzero default substitution" {
    var f = try Fixture.init(1);
    defer f.deinit();
    try f.record('F', "manual_control_setpoint:bool valid;float throttle;uint64_t timestamp;float yaw;float pitch;float roll;uint8_t extra;");
    try f.subscription(1, 2, "manual_control_setpoint");
    var d: ulog.Diagnostic = .{};
    var c = try inspectBytes(Fixture.a, f.bytes.items, .{}, &d);
    defer c.deinit();
    try std.testing.expect(px4.compatible(.sticks, &c, 0));
    try std.testing.expectEqual(@as(?u8, null), px4.defaults(&c).sticks);
}

test "ULog airspeed accepts newer PX4 airspeed_source schema" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var f = try Fixture.init(1);
    defer f.deinit();
    try f.record('F', "airspeed_validated:uint64_t timestamp;float indicated_airspeed_m_s;int8_t airspeed_source;");
    try f.subscription(4, 0, "airspeed_validated");
    var air: [13]u8 = @splat(0);
    std.mem.writeInt(u64, air[0..8], 1000000, .little);
    std.mem.writeInt(u32, air[8..12], @bitCast(@as(f32, 12.5)), .little);
    air[12] = 1;
    try f.sample(4, &air);
    std.mem.writeInt(u64, air[0..8], 2000000, .little);
    air[12] = 255;
    try f.sample(4, &air);
    std.mem.writeInt(u64, air[0..8], 3000000, .little);
    air[12] = 0;
    try f.sample(4, &air);
    var d: ulog.Diagnostic = .{};
    var c = try inspectBytes(Fixture.a, f.bytes.items, .{}, &d);
    defer c.deinit();
    try std.testing.expect(px4.compatible(.airspeed, &c, 0));
    try std.testing.expectEqual(@as(?u8, 0), px4.defaults(&c).airspeed);
    var broken = try Fixture.init(1);
    defer broken.deinit();
    try broken.record('F', "airspeed_validated:uint64_t timestamp;float indicated_airspeed_m_s;");
    try broken.subscription(4, 0, "airspeed_validated");
    var c2 = try inspectBytes(Fixture.a, broken.bytes.items, .{}, &d);
    defer c2.deinit();
    try std.testing.expect(!px4.compatible(.airspeed, &c2, 0));
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "test.ulg", .data = f.bytes.items });
    const path = try std.fmt.allocPrint(Fixture.a, ".zig-cache/tmp/{s}/test.ulg", .{tmp.sub_path});
    defer Fixture.a.free(path);
    var catalog = try ulog.inspect(std.testing.io, Fixture.a, path, .{}, &d);
    defer catalog.deinit();
    var candidate = try px4.extract(std.testing.io, Fixture.a, &catalog, .{ .airspeed = 0 }, &d);
    defer candidate.deinit(Fixture.a);
    const Sample = @import("telemetry/types.zig").Sample(f32);
    const expected = [_]Sample{
        .{ .timestamp_us = 1000000, .value = 12.5, .valid = true },
        .{ .timestamp_us = 2000000, .value = 12.5, .valid = false },
        .{ .timestamp_us = 3000000, .value = 12.5, .valid = true },
    };
    try std.testing.expectEqualSlices(Sample, &expected, candidate.airspeed.?.samples);
}

fn extractionAllocations(a: std.mem.Allocator, path: []const u8) !void {
    var d: ulog.Diagnostic = .{};
    var catalog = try ulog.inspect(std.testing.io, a, path, .{}, &d);
    defer catalog.deinit();
    var candidate = try px4.extract(std.testing.io, a, &catalog, .{ .sticks = 2, .airspeed = 0 }, &d);
    defer candidate.deinit(a);
    try std.testing.expectEqual(@as(u64, 9007199254740993), candidate.sticks.?.samples[0].timestamp_us);
    try std.testing.expectEqual(@as(f32, 0), candidate.sticks.?.samples[0].value.throttle);
    try std.testing.expect(!candidate.sticks.?.samples[1].valid);
    try std.testing.expect(!candidate.airspeed.?.samples[0].valid);
    const expected_air = [_]@import("telemetry/types.zig").Sample(f32){.{ .timestamp_us = 9007199254740994, .value = -4, .valid = false }};
    try std.testing.expectEqualSlices(@import("telemetry/types.zig").Sample(f32), &expected_air, candidate.airspeed.?.samples);
}
test "ULog extraction reordered fields duplicates invalid measurements allocation failures and changed files" {
    var f = try Fixture.init(1);
    defer f.deinit();
    try f.record('F', "manual_control_setpoint:bool valid;float throttle;uint64_t timestamp;float yaw;float pitch;float roll;uint8_t extra;uint8_t[2] _padding0;");
    try f.record('F', "airspeed_validated:float indicated_airspeed_m_s;bool airspeed_sensor_measurement_valid;uint64_t timestamp;");
    try f.subscription(71, 2, "manual_control_setpoint");
    try f.subscription(7, 0, "airspeed_validated");
    var sticks: [26]u8 = @splat(0);
    sticks[0] = 1;
    std.mem.writeInt(u32, sticks[1..5], @bitCast(@as(f32, -1)), .little);
    std.mem.writeInt(u64, sticks[5..13], 9007199254740993, .little);
    try f.sample(71, &sticks);
    std.mem.writeInt(u32, sticks[13..17], @bitCast(std.math.nan(f32)), .little);
    try f.sample(71, &sticks);
    var air: [13]u8 = @splat(0);
    std.mem.writeInt(u32, air[0..4], @bitCast(@as(f32, -4)), .little);
    air[4] = 1;
    std.mem.writeInt(u64, air[5..13], 9007199254740994, .little);
    try f.sample(7, &air);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "test.ulg", .data = f.bytes.items });
    const path = try std.fmt.allocPrint(Fixture.a, ".zig-cache/tmp/{s}/test.ulg", .{tmp.sub_path});
    defer Fixture.a.free(path);
    try std.testing.checkAllAllocationFailures(Fixture.a, extractionAllocations, .{path});
    var d: ulog.Diagnostic = .{};
    var catalog = try ulog.inspect(std.testing.io, Fixture.a, path, .{}, &d);
    defer catalog.deinit();
    try std.testing.expectError(error.NoSelectedStreams, px4.extract(std.testing.io, Fixture.a, &catalog, .{}, &d));
    try std.testing.expectError(error.SelectedTopicMissing, px4.extract(std.testing.io, Fixture.a, &catalog, .{ .sticks = 0 }, &d));
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "test.ulg", .data = f.bytes.items[0..16] });
    try std.testing.expectError(error.FileChanged, px4.extract(std.testing.io, Fixture.a, &catalog, .{ .sticks = 2 }, &d));
}

test "ULog discovery and imports preserve playback on inspection and import failure" {
    const Source = @import("telemetry/log_source.zig");
    const Session = @import("telemetry/session.zig");
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var f = try Fixture.init(1);
    defer f.deinit();
    try f.record('F', "airspeed_validated:uint64_t timestamp;float indicated_airspeed_m_s;bool airspeed_sensor_measurement_valid;");
    try f.subscription(9, 0, "airspeed_validated");
    var payload: [13]u8 = @splat(0);
    std.mem.writeInt(u64, payload[0..8], 100, .little);
    std.mem.writeInt(u32, payload[8..12], @bitCast(@as(f32, 4)), .little);
    payload[12] = 1;
    try f.sample(9, &payload);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "test.ulg", .data = f.bytes.items });
    const path = try std.fmt.allocPrint(Fixture.a, ".zig-cache/tmp/{s}/test.ulg", .{tmp.sub_path});
    defer Fixture.a.free(path);
    var source: Source = .{};
    defer source.deinit(Fixture.a);
    var session: Session = .{ .allocator = Fixture.a };
    defer session.deinit();
    try std.testing.expect(source.inspect(std.testing.io, Fixture.a, path));
    try std.testing.expect(source.importSelected(std.testing.io, &session));
    session.offset_seconds = 8;
    try std.testing.expect(source.inspect(std.testing.io, Fixture.a, path));
    try std.testing.expectEqual(@as(f64, 8), session.offset_seconds);
    try std.testing.expect(!source.inspect(std.testing.io, Fixture.a, "this-file-does-not-exist.ulg"));
    try std.testing.expectEqualStrings(path, source.catalog.?.path);
    try std.testing.expectEqual(@as(?u8, 0), source.selection.airspeed);
    source.selection = .{};
    try std.testing.expect(!source.importSelected(std.testing.io, &session));
    try std.testing.expectEqual(@as(f64, 8), session.offset_seconds);
    try std.testing.expectEqualStrings(path, source.active_path.?);
    try std.testing.expectEqual(@as(f32, 4), session.airspeed.?.samples[0].value);
}

test "ULog primitive widths unaligned scalars depth overflow and selected type diagnostics" {
    var c = ulog.Catalog.init(Fixture.a, .{ .nesting = 2 });
    defer c.deinit();
    try ulog.schema.add(&c, "all:int8_t a;uint8_t b;int16_t c;uint16_t d;int32_t e;uint32_t f;int64_t g;uint64_t h;float i;double j;bool k;char l;");
    try std.testing.expectEqual(@as(usize, 44), (try ulog.schema.resolveLayout(&c, 0)).size);
    try std.testing.expectEqual(@as(usize, 6), (try ulog.schema.findField(&c, 0, "e")).offset);
    try ulog.schema.add(&c, "a:b child;");
    try ulog.schema.add(&c, "b:d child;");
    try ulog.schema.add(&c, "d:float value;");
    try std.testing.expectError(error.NestingLimit, ulog.schema.resolveLayout(&c, 1));
    try ulog.schema.add(&c, "overflow:double[18446744073709551615] values;");
    try std.testing.expectError(error.Overflow, ulog.schema.resolveLayout(&c, 4));
    var diagnostic: ulog.Diagnostic = .{};
    try std.testing.expectError(error.WrongFieldType, ulog.schema.requireField(&c, 0, "h", .float, &diagnostic));
    try std.testing.expectEqualStrings("h", std.mem.sliceTo(&diagnostic.field, 0));
    try std.testing.expectError(error.ShortScalar, ulog.decode.integer(u64, "short", 1));
}

test "ULog short known metadata incomplete headers subscriptions and payload corruption" {
    var d: ulog.Diagnostic = .{};
    for ("BARMIPQLCSOD") |kind| {
        var f = try Fixture.init(1);
        defer f.deinit();
        try f.record(kind, "");
        if (inspectBytes(Fixture.a, f.bytes.items, .{}, &d)) |catalog| {
            var c = catalog;
            c.deinit();
            return error.ExpectedMetadataFailure;
        } else |_| {}
        try std.testing.expectEqual(@as(u64, 16), d.offset);
        try std.testing.expectEqual(kind, d.record);
    }
    var f = try Fixture.init(1);
    defer f.deinit();
    try f.record('F', "topic:uint64_t timestamp;");
    try f.subscription(1, 0, "topic");
    try f.subscription(1, 1, "topic");
    try std.testing.expectError(error.ConflictingSubscription, inspectBytes(Fixture.a, f.bytes.items, .{}, &d));
    // Trim the second subscription, then give a known layout a short payload.
    f.bytes.items.len -= 11;
    try f.sample(1, "short");
    try std.testing.expectError(error.WrongPayloadLength, inspectBytes(Fixture.a, f.bytes.items, .{}, &d));
    var tail = try Fixture.init(1);
    defer tail.deinit();
    try tail.bytes.append(Fixture.a, 1);
    var c = try inspectBytes(Fixture.a, tail.bytes.items, .{}, &d);
    defer c.deinit();
    try std.testing.expectEqual(ulog.types.WarningKind.truncated_tail, c.warnings.items[0].kind);
}

test "ULog selected decreasing timestamps and out of range axes fail without leaking" {
    var f = try Fixture.init(1);
    defer f.deinit();
    try f.record('F', "manual_control_setpoint:uint64_t timestamp;float roll;float pitch;float yaw;float throttle;bool valid;");
    try f.subscription(1, 0, "manual_control_setpoint");
    var sample: [25]u8 = @splat(0);
    std.mem.writeInt(u64, sample[0..8], 200, .little);
    sample[24] = 1;
    try f.sample(1, &sample);
    std.mem.writeInt(u64, sample[0..8], 100, .little);
    try f.sample(1, &sample);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(Fixture.a, ".zig-cache/tmp/{s}/test.ulg", .{tmp.sub_path});
    defer Fixture.a.free(path);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "test.ulg", .data = f.bytes.items });
    var d: ulog.Diagnostic = .{};
    var c = try ulog.inspect(std.testing.io, Fixture.a, path, .{}, &d);
    defer c.deinit();
    try std.testing.expectError(error.DecreasingTimestamp, px4.extract(std.testing.io, Fixture.a, &c, .{ .sticks = 0 }, &d));
    // A fresh inspection of the modified file validates identity but not semantics.
    std.mem.writeInt(u32, f.bytes.items[f.bytes.items.len - 17 ..][0..4], @bitCast(@as(f32, 2)), .little);
    std.mem.writeInt(u64, f.bytes.items[f.bytes.items.len - 25 ..][0..8], 300, .little);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "test.ulg", .data = f.bytes.items });
    var changed = try ulog.inspect(std.testing.io, Fixture.a, path, .{}, &d);
    defer changed.deinit();
    try std.testing.expectError(error.AxisOutOfRange, px4.extract(std.testing.io, Fixture.a, &changed, .{ .sticks = 0 }, &d));
    try std.testing.expectEqualStrings("roll", std.mem.sliceTo(&d.field, 0));
}

test "relative altitude follows the latest home, else the altitude at arming" {
    const types = @import("telemetry/types.zig");
    const S = types.Sample(types.Altitude);
    var samples = [_]S{
        .{ .timestamp_us = 10, .value = .{ .amsl_m = 100 }, .valid = true },
        .{ .timestamp_us = 20, .value = .{ .amsl_m = 101 }, .valid = true },
        .{ .timestamp_us = 30, .value = .{ .amsl_m = 0 }, .valid = false },
        .{ .timestamp_us = 40, .value = .{ .amsl_m = 130 }, .valid = true },
        .{ .timestamp_us = 50, .value = .{ .amsl_m = 102 }, .valid = true },
    };
    px4.applyRelative(&samples, &.{ .{ .timestamp_us = 15, .amsl_m = 100.5 }, .{ .timestamp_us = 45, .amsl_m = 102 } });
    try std.testing.expectEqual(@as(?f32, null), samples[0].value.relative_m);
    try std.testing.expectEqual(@as(?f32, 0.5), samples[1].value.relative_m);
    try std.testing.expectEqual(@as(?f32, null), samples[2].value.relative_m);
    try std.testing.expectEqual(@as(?f32, 29.5), samples[3].value.relative_m);
    try std.testing.expectEqual(@as(?f32, 0), samples[4].value.relative_m);

    // Arm before any sample takes the first valid one; an arm at 35 takes the
    // latest valid sample at or before it (101 at 20, skipping the invalid one).
    var out: [3]px4.Reference = undefined;
    const refs = px4.armingReferences(&samples, &.{ 5, 35 }, &out);
    try std.testing.expectEqual(@as(usize, 2), refs.len);
    try std.testing.expectEqual(px4.Reference{ .timestamp_us = 5, .amsl_m = 100 }, refs[0]);
    try std.testing.expectEqual(px4.Reference{ .timestamp_us = 35, .amsl_m = 101 }, refs[1]);
    px4.applyRelative(&samples, refs);
    try std.testing.expectEqual(@as(?f32, 0), samples[0].value.relative_m);
    try std.testing.expectEqual(@as(?f32, 29), samples[3].value.relative_m);
}
