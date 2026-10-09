//! Pending discovery is separate from normalized playback and active provenance.
const std = @import("std");
const ulog = @import("../ulog.zig");
const px4 = @import("importers/px4_ulog.zig");
const px4_graphs = @import("importers/px4_graphs.zig");
const Graphs = @import("graphs.zig");
const Session = @import("session.zig");
const Source = @This();

catalog: ?ulog.Catalog = null,
selection: px4.Selection = .{},
active_path: ?[]const u8 = null,
graphs: Graphs.Set = .{},
graph_revision: u64 = 0,
message: [512:0]u8 = @splat(0),

pub fn deinit(self: *Source, a: std.mem.Allocator) void {
    if (self.catalog) |*c| c.deinit();
    self.clearProvenance(a);
}
pub fn clearProvenance(self: *Source, a: std.mem.Allocator) void {
    self.graphs.deinit(a);
    self.graph_revision +%= 1;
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
    var candidate = px4.extract(io, session.allocator, catalog, self.selection, &d) catch |err| blk: {
        if (err == error.NoSelectedStreams and std.meta.eql(px4.defaults(catalog), px4.Selection{})) break :blk px4.Candidate{};
        d.formatMessage(catalog.path, err, &self.message);
        return false;
    };
    defer candidate.deinit(session.allocator);
    var graph_candidate = px4_graphs.extract(io, session.allocator, catalog, &d) catch |err| {
        d.formatMessage(catalog.path, err, &self.message);
        return false;
    };
    defer graph_candidate.deinit(session.allocator);
    var has_overlay = false;
    inline for (@import("types.zig").kinds) |kind| if (@field(candidate, @tagName(kind)) != null) {
        has_overlay = true;
    };
    if (!has_overlay and graph_candidate.series.items.len == 0) {
        d.formatMessage(catalog.path, error.NoSelectedStreams, &self.message);
        return false;
    }
    const path = session.allocator.dupe(u8, catalog.path) catch |err| {
        d.formatMessage(catalog.path, err, &self.message);
        return false;
    };
    if (has_overlay) {
        session.replaceSources(candidate) catch |err| {
            session.allocator.free(path);
            d.formatMessage(catalog.path, err, &self.message);
            return false;
        };
    } else {
        session.deinit();
        session.origin_us = graph_candidate.origin_us;
        session.offset_seconds = 0;
        session.revision +%= 1;
    }
    candidate = .{};
    self.clearProvenance(session.allocator);
    self.active_path = path;
    self.graphs = graph_candidate;
    graph_candidate = .{};
    _ = std.fmt.bufPrintZ(&self.message, "Imported selected telemetry; offset reset once.", .{}) catch unreachable;
    return true;
}
