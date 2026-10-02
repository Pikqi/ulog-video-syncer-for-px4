//! Optional offline comparison against pyulog CSV exports, no GUI dependency.
const std = @import("std");
const ulog = @import("ulog.zig");
const px4 = @import("telemetry/importers/px4_ulog.zig");
const csv = @import("telemetry/importers/csv.zig");
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.ExpectedLogKindCsv;
    var d: ulog.Diagnostic = .{};
    var c = try ulog.inspect(init.io, init.gpa, args[1], .{}, &d);
    defer c.deinit();
    inline for (.{ @import("telemetry/types.zig").Kind.sticks, @import("telemetry/types.zig").Kind.airspeed }) |kind| {
        if (std.mem.eql(u8, args[2], @tagName(kind))) {
            var candidate = try px4.extract(init.io, init.gpa, &c, if (kind == .sticks) .{ .sticks = 0 } else .{ .airspeed = 0 }, &d);
            defer candidate.deinit(init.gpa);
            var message: [512:0]u8 = @splat(0);
            var baseline = try csv.load(kind, init.io, init.gpa, args[3], &message);
            defer baseline.deinit(init.gpa);
            const direct = if (kind == .sticks) candidate.sticks.? else candidate.airspeed.?;
            if (baseline.samples.len != direct.samples.len) return error.CountMismatch;
            for (baseline.samples, direct.samples) |a, b| {
                if (a.timestamp_us != b.timestamp_us or a.valid != b.valid) return error.SampleMismatch;
                if (kind == .sticks) {
                    inline for (.{ "roll", "pitch", "yaw", "throttle" }) |field| try compare(@field(a.value, field), @field(b.value, field));
                } else try compare(a.value, b.value);
            }
            std.log.info("Matched {d} {s} samples against CSV (exact timestamps/validity, float tolerance 1e-6)", .{ direct.samples.len, @tagName(kind) });
            return;
        }
    }
    return error.ExpectedSticksOrAirspeed;
}
fn compare(a: f32, b: f32) !void {
    if (std.math.isNan(a) and std.math.isNan(b)) return;
    if (a == b) return;
    if (!std.math.isFinite(a) or !std.math.isFinite(b) or @abs(a - b) > 1e-6) return error.ValueMismatch;
}
