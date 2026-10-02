const std = @import("std");
const csv = @import("../../csv.zig");
const types = @import("../types.zig");
const mapping = @import("px4_csv.zig");
const Kind = types.Kind;
const Value = types.Value;

/// Returns an owned, normalized stream. No borrowed CSV data escapes this call.
pub fn load(comptime kind: Kind, io: std.Io, allocator: std.mem.Allocator, path: []const u8, message: *[512:0]u8) !types.Stream(Value(kind)) {
    var diagnostic: csv.Diagnostic = .{};
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(64 * 1024 * 1024)) catch |err| {
        failure(message, path, diagnostic, err);
        return err;
    };
    defer allocator.free(bytes);
    const samples = parse(kind, allocator, bytes, &diagnostic) catch |err| {
        // Headers can borrow bytes: format the diagnostic before freeing the file.
        failure(message, path, diagnostic, err);
        return err;
    };
    errdefer allocator.free(samples);
    const owned_path = allocator.dupe(u8, path) catch |err| {
        failure(message, path, diagnostic, err);
        return err;
    };
    return .{ .samples = samples, .path = owned_path };
}

fn failure(message: *[512:0]u8, path: []const u8, d: csv.Diagnostic, err: anyerror) void {
    _ = std.fmt.bufPrintZ(message, "{s}: line {d}, column '{s}': {s}", .{ path, d.line, d.column, @errorName(err) }) catch {
        _ = std.fmt.bufPrintZ(message, "Import failed: {s} (path/diagnostic too long)", .{@errorName(err)}) catch unreachable;
    };
}

pub fn parse(comptime kind: Kind, allocator: std.mem.Allocator, bytes: []const u8, diagnostic: *csv.Diagnostic) ![]types.Sample(Value(kind)) {
    var reader = try csv.Reader.init(bytes, diagnostic);
    const timestamp = try reader.column("timestamp", diagnostic);
    const names = if (kind == .sticks) &mapping.stick_columns else &[_][]const u8{mapping.airspeed_column};
    var indices: [names.len]usize = undefined;
    for (names, 0..) |name, i| indices[i] = try reader.column(name, diagnostic);
    const validity_name = if (kind == .sticks) "valid" else "airspeed_sensor_measurement_valid";
    const validity = try reader.column(validity_name, diagnostic);
    var samples: std.ArrayList(types.Sample(Value(kind))) = .empty;
    errdefer samples.deinit(allocator);
    while (try reader.next(diagnostic)) |cells| {
        diagnostic.column = "timestamp";
        const time = try std.fmt.parseInt(u64, cells[timestamp], 10);
        if (samples.items.len > 0 and time < samples.items[samples.items.len - 1].timestamp_us) return error.DecreasingTimestamp;
        diagnostic.column = validity_name;
        const flag = try std.fmt.parseInt(u8, cells[validity], 10);
        if (flag > 1) return error.InvalidValidityFlag;
        var valid = flag == 1;
        var values: [names.len]f32 = undefined;
        for (indices, 0..) |index, i| {
            diagnostic.column = names[i];
            values[i] = try std.fmt.parseFloat(f32, cells[index]);
            if (!std.math.isFinite(values[i])) valid = false;
        }
        const value: Value(kind) = if (kind == .sticks) blk: {
            for (values) |v| if (std.math.isFinite(v) and @abs(v) > 1.001) return error.AxisOutOfRange;
            break :blk .{ .roll = values[0], .pitch = values[1], .yaw = values[2], .throttle = (values[3] + 1) / 2 };
        } else blk: {
            if (std.math.isFinite(values[0]) and values[0] < 0) valid = false;
            break :blk values[0];
        };
        if (samples.items.len >= 2_000_000) return error.TooManySamples;
        try samples.append(allocator, .{ .timestamp_us = time, .value = value, .valid = valid });
    }
    if (samples.items.len == 0) return error.NoSamples;
    return samples.toOwnedSlice(allocator);
}

test "reordered fields exact timestamps and normalized throttle" {
    var d: csv.Diagnostic = .{};
    const samples = try parse(.sticks, std.testing.allocator, "valid,throttle,yaw,pitch,roll,timestamp,extra\n1,-1,0.5,0,0,9007199254740993,nan\n1,1,0,0,0,9007199254740994,0", &d);
    defer std.testing.allocator.free(samples);
    try std.testing.expectEqual(@as(u64, 9007199254740993), samples[0].timestamp_us);
    try std.testing.expectEqual(@as(f32, 0), samples[0].value.throttle);
    try std.testing.expectEqual(@as(f32, 1), samples[1].value.throttle);
}

test "invalid measurements retained and decreasing times rejected" {
    var d: csv.Diagnostic = .{};
    const header = "timestamp,indicated_airspeed_m_s,airspeed_sensor_measurement_valid\n";
    const samples = try parse(.airspeed, std.testing.allocator, header ++ "1,nan,1\n2,4,0", &d);
    defer std.testing.allocator.free(samples);
    try std.testing.expect(!samples[0].valid and !samples[1].valid);
    try std.testing.expectError(error.DecreasingTimestamp, parse(.airspeed, std.testing.allocator, header ++ "2,4,1\n1,4,1", &d));
}

fn allocationTest(allocator: std.mem.Allocator) !void {
    var d: csv.Diagnostic = .{};
    const samples = try parse(.airspeed, allocator, "timestamp,indicated_airspeed_m_s,airspeed_sensor_measurement_valid\n1,4,1\n2,5,1", &d);
    defer allocator.free(samples);
}

test "all allocation failures clean up" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationTest, .{});
}

test "diagnostics identify malformed measurements and missing columns" {
    var d: csv.Diagnostic = .{};
    try std.testing.expectError(error.InvalidCharacter, parse(.airspeed, std.testing.allocator, "timestamp,indicated_airspeed_m_s,airspeed_sensor_measurement_valid\n1,oops,1", &d));
    try std.testing.expectEqual(@as(usize, 2), d.line);
    try std.testing.expectEqualStrings("indicated_airspeed_m_s", d.column);
    try std.testing.expectError(error.MissingColumn, parse(.sticks, std.testing.allocator, "timestamp\n1", &d));
}
