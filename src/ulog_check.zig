const std = @import("std");
const ulog = @import("ulog.zig");
const px4 = @import("telemetry/importers/px4_ulog.zig");
const Session = @import("telemetry/session.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3 or (!std.mem.eql(u8, args[1], "--list") and !std.mem.eql(u8, args[1], "--validate"))) return error.UsageCheckUlogListOrValidatePath;
    var d: ulog.Diagnostic = .{};
    var c = ulog.inspect(init.io, init.gpa, args[2], .{}, &d) catch |err| {
        var message: [512:0]u8 = undefined;
        d.formatMessage(args[2], err, &message);
        std.log.err("{s}", .{std.mem.sliceTo(&message, 0)});
        return err;
    };
    defer c.deinit();
    var buffer: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writer(init.io, &buffer);
    const w = &output.interface;
    try w.print("ULog version {d}; start {d} us; {d} definitions\n", .{ c.version, c.start_timestamp, c.schemas.items.len });
    for (c.topics.items, 0..) |topic, i| {
        try w.print("{s}/{d}: {d} records{s}; IDs", .{ topic.name, topic.multi_id, topic.records, if (topic.records == 0) " (subscribed, no data)" else "" });
        for (topic.subscription_ids.items) |id| try w.print(" {d}", .{id});
        try w.print("; time {any}..{any};", .{ topic.first_timestamp, topic.last_timestamp });
        inline for (@import("telemetry/types.zig").kinds) |kind| try w.print(" {s}={any}", .{ @tagName(kind), px4.compatible(kind, &c, i) });
        try w.print("; layout={s}\n", .{if (topic.layout_failure) |err| @errorName(err) else "resolved"});
    }
    for ("IMPQLCSO") |kind| try w.print("Container {c}: {d}\n", .{ kind, c.counts[kind] });
    try w.print("Dropout duration total: {d} ms (no temporal invalidation)\n", .{c.dropout_duration_ms});
    for (c.warnings.items) |warning| try w.print("Warning {s} at {d} ({d} occurrences, record {d})\n", .{ @tagName(warning.kind), warning.offset, warning.occurrences, warning.record });
    if (c.suppressed_warnings > 0) try w.print("Additional warning categories suppressed: {d}\n", .{c.suppressed_warnings});
    if (std.mem.eql(u8, args[1], "--validate")) {
        var selection = px4.defaults(&c);
        var i: usize = 3;
        while (i < args.len) : (i += 2) {
            if (i + 1 >= args.len) return error.MissingInstance;
            const instance = if (std.mem.eql(u8, args[i + 1], "none")) null else try std.fmt.parseInt(u8, args[i + 1], 10);
            var recognized = false;
            inline for (@import("telemetry/types.zig").kinds) |kind| {
                if (std.mem.eql(u8, args[i], "--" ++ @tagName(kind) ++ "-instance")) {
                    @field(selection, @tagName(kind)) = instance;
                    recognized = true;
                }
            }
            if (!recognized) return error.UnknownOption;
        }
        var candidate = px4.extract(init.io, init.gpa, &c, selection, &d) catch |err| {
            var message: [512:0]u8 = undefined;
            d.formatMessage(args[2], err, &message);
            std.log.err("{s}", .{std.mem.sliceTo(&message, 0)});
            return err;
        };
        defer candidate.deinit(init.gpa);
        var session: Session = .{ .allocator = init.gpa };
        defer session.deinit();
        try session.replaceSources(candidate);
        candidate = .{};
        inline for (@import("telemetry/types.zig").kinds) |kind| {
            const field = @tagName(kind);
            if (@field(session, field)) |s| {
                for (s.samples, 0..) |sample, index| {
                    // The final duplicate is the held measurement at this time.
                    if (index + 1 < s.samples.len and s.samples[index + 1].timestamp_us == sample.timestamp_us) continue;
                    const position = @as(f64, @floatFromInt(sample.timestamp_us - session.origin_us)) / 1e6;
                    const target = @import("telemetry/lookup.zig").targetTime(session.origin_us, position, 0) orelse return error.TimestampMismatch;
                    if (target != sample.timestamp_us) return error.TimestampMismatch;
                    const result = @field(session.snapshot(position), field);
                    if (sample.valid) {
                        if (result != .available or !std.meta.eql(sample.value, result.available)) return error.LookupMismatch;
                    } else if (result != .unavailable) return error.InvalidSampleDisplayed;
                }
                try w.print("Validated {d} {s} samples\n", .{ s.samples.len, field });
            }
        }
    } else if (args.len != 3) return error.UnknownOption;
    try w.flush();
}
