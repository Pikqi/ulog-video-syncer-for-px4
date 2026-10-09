//! Owned, format-independent plotting data, separate from held-value overlays.
const std = @import("std");
const types = @import("types.zig");
const plot = @import("plot.zig");

pub const Group = enum {
    altitude,
    roll,
    pitch,
    yaw,
    roll_rate,
    pitch_rate,
    yaw_rate,
    local_x,
    local_y,
    local_z,
    velocity,
    vision_position,
    vision_velocity,
    vision_attitude,
    vision_rates,
    vision_latency,
    airspeed,
    tecs,
    controls,
    actuators,
    motors,
    servos,
    outputs,
    rpm,
    acceleration,
    vibration,
    gyro,
    fifo_accel,
    fifo_gyro,
    magnetic,
    distance,
    gps_uncertainty,
    gps_noise,
    thrust_magnetic,
    power,
    temperature,
    estimator,
    failsafe,
    cpu,
    sampling,
};
pub const groups = std.enums.values(Group);
pub fn title(group: Group) [:0]const u8 {
    return switch (group) {
        .altitude => "Altitude Estimate [m]",
        .roll => "Roll Angle [deg]",
        .pitch => "Pitch Angle [deg]",
        .yaw => "Yaw Angle [deg]",
        .roll_rate => "Roll Angular Rate [deg/s]",
        .pitch_rate => "Pitch Angular Rate [deg/s]",
        .yaw_rate => "Yaw Angular Rate [deg/s]",
        .local_x => "Local Position X [m]",
        .local_y => "Local Position Y [m]",
        .local_z => "Local Position Z [m]",
        .velocity => "Velocity [m/s]",
        .vision_position => "Visual Odometry Position [m]",
        .vision_velocity => "Visual Odometry Velocity [m/s]",
        .vision_attitude => "Visual Odometry Attitude [deg]",
        .vision_rates => "Visual Odometry Angular Rate [deg/s]",
        .vision_latency => "Visual Odometry Latency [ms]",
        .airspeed => "Airspeed / Ground Speed [m/s]",
        .tecs => "TECS Height Rate [m/s]",
        .controls => "Manual Control Inputs",
        .actuators => "Actuator Controls / Torque / Thrust",
        .motors => "Motor Outputs",
        .servos => "Servo Outputs",
        .outputs => "Actuator Outputs",
        .rpm => "Motor RPM",
        .acceleration => "Raw Acceleration [m/s^2]",
        .vibration => "Vibration Metrics [m/s^2]",
        .gyro => "Raw Angular Speed [deg/s]",
        .fifo_accel => "Raw Acceleration FIFO [m/s^2]",
        .fifo_gyro => "Raw Gyro FIFO [deg/s]",
        .magnetic => "Raw Magnetic Field [gauss]",
        .distance => "Distance Sensor [m]",
        .gps_uncertainty => "GPS Uncertainty",
        .gps_noise => "GPS Noise & Jamming",
        .thrust_magnetic => "Thrust and Magnetic Field",
        .power => "Power",
        .temperature => "Temperature [C]",
        .estimator => "Estimator Flags",
        .failsafe => "Failsafe Flags",
        .cpu => "CPU & RAM [0..1]",
        .sampling => "Sampling Regularity [us]",
    };
}

pub const Series = struct {
    group: Group,
    label: [:0]const u8,
    samples: std.ArrayList(types.Sample(f32)) = .empty,
    step: bool = false,
    columns: ?[]plot.Column = null,
};
pub const Set = struct {
    series: std.ArrayList(Series) = .empty,
    origin_us: u64 = 0,
    end_us: u64 = 0,
    sample_bytes: usize = 0,

    pub fn deinit(self: *Set, a: std.mem.Allocator) void {
        for (self.series.items) |*s| {
            a.free(s.label);
            s.samples.deinit(a);
            if (s.columns) |cols| a.free(cols);
        }
        self.series.deinit(a);
        self.* = .{};
    }
    pub fn count(self: *const Set, group: Group) usize {
        var n: usize = 0;
        for (self.series.items) |s| if (s.group == group and s.samples.items.len > 0) {
            n += 1;
        };
        return n;
    }
};
