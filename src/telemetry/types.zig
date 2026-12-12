const std = @import("std");

pub const Sticks = struct { roll: f32, pitch: f32, yaw: f32, throttle: f32 };
pub const Attitude = struct { roll: f32, pitch: f32, yaw: f32 }; // radians
/// `relative_m` is the height above the home altitude PX4 set at arming (and
/// refreshed at takeoff/landing), or above the altitude at the last arming when
/// the log has no home position; null before the first reference.
pub const Altitude = struct { amsl_m: f32, relative_m: ?f32 = null };
pub const Battery = struct { voltage_v: f32, current_a: f32, remaining: f32 };
pub const FlightMode = struct { nav_state: u8, arming_state: u8 };
pub const Position = struct { latitude_deg: f64, longitude_deg: f64 };
pub const Kind = enum { sticks, airspeed, attitude, altitude, position, ground_speed, battery, flight_mode, vibration };
pub const kinds = std.enums.values(Kind);
pub fn Value(comptime kind: Kind) type {
    return switch (kind) {
        .sticks => Sticks,
        .airspeed, .ground_speed, .vibration => f32,
        .attitude => Attitude,
        .altitude => Altitude,
        .position => Position,
        .battery => Battery,
        .flight_mode => FlightMode,
    };
}
pub const Sources = struct {
    sticks: ?Stream(Sticks) = null,
    airspeed: ?Stream(f32) = null,
    attitude: ?Stream(Attitude) = null,
    altitude: ?Stream(Altitude) = null,
    position: ?Stream(Position) = null,
    ground_speed: ?Stream(f32) = null,
    battery: ?Stream(Battery) = null,
    flight_mode: ?Stream(FlightMode) = null,
    vibration: ?Stream(f32) = null,

    pub fn deinit(self: *Sources, allocator: std.mem.Allocator) void {
        inline for (kinds) |kind| {
            if (@field(self, @tagName(kind))) |*s| s.deinit(allocator);
        }
        self.* = .{};
    }
};
pub fn Sample(comptime T: type) type {
    return struct { timestamp_us: u64, value: T, valid: bool };
}
pub fn Stream(comptime T: type) type {
    return struct {
        samples: []Sample(T),
        path: []const u8,
        max_age_us: u64 = 500_000,

        /// Importers must supply nonempty, sorted samples in a common microsecond
        /// clock: axes -1..1, throttle 0..1, indicated airspeed in m/s.
        pub fn validate(self: @This()) !void {
            if (self.samples.len == 0) return error.NoSamples;
            var previous: u64 = 0;
            for (self.samples) |sample| {
                if (sample.timestamp_us < previous) return error.DecreasingTimestamp;
                previous = sample.timestamp_us;
                if (!sample.valid) continue;
                if (T == Sticks) {
                    const v = sample.value;
                    for ([_]f32{ v.roll, v.pitch, v.yaw }) |axis| {
                        if (!std.math.isFinite(axis) or @abs(axis) > 1.001) return error.InvalidNormalizedValue;
                    }
                    if (!std.math.isFinite(v.throttle) or v.throttle < 0 or v.throttle > 1.001) return error.InvalidNormalizedValue;
                } else if (T == Attitude) {
                    for ([_]f32{ sample.value.roll, sample.value.pitch, sample.value.yaw }) |v| {
                        if (!std.math.isFinite(v)) return error.InvalidNormalizedValue;
                    }
                } else if (T == Altitude) {
                    if (!std.math.isFinite(sample.value.amsl_m)) return error.InvalidNormalizedValue;
                    if (sample.value.relative_m) |r| if (!std.math.isFinite(r)) return error.InvalidNormalizedValue;
                } else if (T == Position) {
                    const v = sample.value;
                    if (!std.math.isFinite(v.latitude_deg) or !std.math.isFinite(v.longitude_deg) or v.latitude_deg < -90 or v.latitude_deg > 90 or v.longitude_deg < -180 or v.longitude_deg > 180) return error.InvalidNormalizedValue;
                } else if (T == Battery) {
                    const v = sample.value;
                    if (!std.math.isFinite(v.voltage_v) or v.voltage_v < 0 or !std.math.isFinite(v.current_a) or v.current_a < 0 or !std.math.isFinite(v.remaining) or v.remaining < 0 or v.remaining > 1) return error.InvalidNormalizedValue;
                } else if (T != FlightMode) {
                    if (!std.math.isFinite(sample.value) or sample.value < 0) return error.InvalidNormalizedValue;
                }
            }
        }

        pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            allocator.free(self.samples);
            allocator.free(self.path);
        }
    };
}
pub const Reason = enum { not_loaded, no_video_position, outside_range, invalid_sample, stale_sample };
pub fn Result(comptime T: type) type {
    return union(enum) { available: T, unavailable: Reason };
}
pub const Snapshot = struct {
    sticks: Result(Sticks) = .{ .unavailable = .not_loaded },
    airspeed: Result(f32) = .{ .unavailable = .not_loaded },
    attitude: Result(Attitude) = .{ .unavailable = .not_loaded },
    altitude: Result(Altitude) = .{ .unavailable = .not_loaded },
    position: Result(Position) = .{ .unavailable = .not_loaded },
    ground_speed: Result(f32) = .{ .unavailable = .not_loaded },
    battery: Result(Battery) = .{ .unavailable = .not_loaded },
    flight_mode: Result(FlightMode) = .{ .unavailable = .not_loaded },
    vibration: Result(f32) = .{ .unavailable = .not_loaded },
};

// PX4 vehicle_status enum values. Preserve numeric codes for newer/custom modes.
pub fn flightModeName(state: u8) []const u8 {
    return switch (state) {
        0 => "Manual",
        1 => "Altitude",
        2 => "Position",
        3 => "Mission",
        4 => "Hold",
        5 => "Return",
        6 => "Position slow",
        7 => "Guided course",
        8 => "Altitude cruise",
        9 => "Manual parking",
        10 => "Acro",
        12 => "Descend",
        13 => "Termination",
        14 => "Offboard",
        15 => "Stabilized",
        17 => "Takeoff",
        18 => "Land",
        19 => "Follow target",
        20 => "Precision land",
        21 => "Orbit",
        22 => "VTOL takeoff",
        else => "Unknown/custom",
    };
}

pub fn armingStateName(state: u8) []const u8 {
    return switch (state) {
        1 => "Disarmed",
        2 => "Armed",
        else => "Unknown arming state",
    };
}

test "stream contract rejects unsorted and nonnormalized samples" {
    var samples = [_]Sample(f32){
        .{ .timestamp_us = 20, .value = 4, .valid = true },
        .{ .timestamp_us = 10, .value = 4, .valid = true },
    };
    const stream: Stream(f32) = .{ .samples = &samples, .path = "memory" };
    try std.testing.expectError(error.DecreasingTimestamp, stream.validate());
    samples[1].timestamp_us = 30;
    samples[1].value = std.math.nan(f32);
    try std.testing.expectError(error.InvalidNormalizedValue, stream.validate());
    samples[1].valid = false;
    try stream.validate();
}
