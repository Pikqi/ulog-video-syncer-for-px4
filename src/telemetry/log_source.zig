//! Pending discovery is separate from normalized playback and active provenance.
const std = @import("std");
const ulog = @import("../ulog.zig");
const px4 = @import("importers/px4_ulog.zig");
const Session = @import("session.zig");
const Source = @This();

catalog: ?ulog.Catalog = null,
selection: px4.Selection = .{},
active_path: ?[]const u8 = null,
message: [512:0]u8 = @splat(0),

pub fn deinit(self: *Source, a: std.mem.Allocator) void {
    if (self.catalog) |*c| c.deinit();
    self.clearProvenance(a);
}
pub fn clearProvenance(self: *Source, a: std.mem.Allocator) void {
    if (self.active_path) |p| a.free(p);
    self.active_path = null;
}
pub fn inspect(self: *Source, io: std.Io, a: std.mem.Allocator, path: []const u8) bool {
    var d: ulog.Diagnostic = .{};
    var next = ulog.inspect(io, a, path, .{}, &d) catch |err| {
        d.formatMessage(path, err, &self.message);
        return false;
    };
    const selection = px4.defaults(&next);
    if (self.catalog) |*old| old.deinit();
    self.catalog = next;
    self.selection = selection;
    _ = std.fmt.bufPrintZ(&self.message, "Inspection complete; playback unchanged.", .{}) catch unreachable;
    return true;
}
pub fn importSelected(self: *Source, io: std.Io, session: *Session) bool {
    const catalog = if (self.catalog) |*c| c else return false;
    var d: ulog.Diagnostic = .{};
    var candidate = px4.extract(io, session.allocator, catalog, self.selection, &d) catch |err| {
        d.formatMessage(catalog.path, err, &self.message);
        return false;
    };
    defer candidate.deinit(session.allocator);
    const path = session.allocator.dupe(u8, catalog.path) catch |err| {
        d.formatMessage(catalog.path, err, &self.message);
        return false;
    };
    session.replaceAll(candidate.sticks, candidate.airspeed) catch |err| {
        session.allocator.free(path);
        d.formatMessage(catalog.path, err, &self.message);
        return false;
    };
    candidate = .{};
    self.clearProvenance(session.allocator);
    self.active_path = path;
    _ = std.fmt.bufPrintZ(&self.message, "Imported selected telemetry; offset reset once.", .{}) catch unreachable;
    return true;
}
