//! Import coordination. Source-specific code produces owned normalized streams;
//! the playback session never reads files or knows their encoding.
const std = @import("std");
const types = @import("types.zig");
const Session = @import("session.zig");
const csv = @import("importers/csv.zig");

pub const Format = enum { px4_csv };
pub const LogSource = @import("log_source.zig");

/// Future importers plug into this dispatch and return the same Stream contract.
pub fn load(session: *Session, comptime kind: types.Kind, format: Format, io: std.Io, path: []const u8) bool {
    var diagnostic: [512:0]u8 = @splat(0);
    var stream = switch (format) {
        .px4_csv => csv.load(kind, io, session.allocator, path, &diagnostic),
    } catch {
        session.message = diagnostic;
        return false;
    };
    session.replace(kind, stream) catch |err| {
        stream.deinit(session.allocator);
        _ = std.fmt.bufPrintZ(&session.message, "Invalid imported telemetry: {s}", .{@errorName(err)}) catch unreachable;
        return false;
    };
    return true;
}
