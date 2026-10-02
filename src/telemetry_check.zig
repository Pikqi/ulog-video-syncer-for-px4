//! Headless real-file import/lookup check; does not depend on graphics libraries.
const std = @import("std");
const Session = @import("telemetry/session.zig");
const lookup = @import("telemetry/lookup.zig");
const importer = @import("telemetry/import.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3) return error.ExpectedStickAndAirspeedCsvPaths;
    var session: Session = .{ .allocator = init.gpa };
    defer session.deinit();
    if (!importer.load(&session, .sticks, .px4_csv, init.io, args[1]) or !importer.load(&session, .airspeed, .px4_csv, init.io, args[2])) {
        std.log.err("{s}", .{std.mem.sliceTo(&session.message, 0)});
        return error.ImportFailed;
    }
    const sticks = session.sticks.?.samples;
    const air = session.airspeed.?.samples;
    // Check every source sample against the shared timeline, with backward queries too.
    for (sticks) |sample| {
        const position = @as(f64, @floatFromInt(sample.timestamp_us - session.origin_us)) / 1e6;
        if (lookup.targetTime(session.origin_us, position, 0) != sample.timestamp_us) return error.TimestampMismatch;
        if (sample.valid and session.snapshot(position).sticks != .available) return error.StickLookupFailed;
    }
    var i = air.len;
    while (i > 0) {
        i -= 1;
        const sample = air[i];
        const position = @as(f64, @floatFromInt(sample.timestamp_us - session.origin_us)) / 1e6;
        const result = session.snapshot(position).airspeed;
        if (sample.valid) {
            if (result != .available or result.available != sample.value) return error.AirspeedLookupFailed;
        } else if (result != .unavailable) return error.InvalidSampleDisplayed;
    }
    session.offset_seconds = -1;
    if (session.snapshot(0).sticks != .unavailable) return error.OffsetLookupFailed;
    std.log.info("Imported and checked {d} stick and {d} airspeed samples; shared origin {d} us", .{ sticks.len, air.len, session.origin_us });
}
