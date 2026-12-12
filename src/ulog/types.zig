const std = @import("std");

pub const Limits = struct {
    scanned_bytes: u64 = 4 * 1024 * 1024 * 1024,
    schemas: usize = 4096,
    string_bytes: usize = 8 * 1024 * 1024,
    fields: usize = 65536,
    nesting: usize = 32,
    subscriptions: usize = 16384,
    topics: usize = 8192,
    warnings: usize = 64,
    samples: usize = 2_000_000,
    sample_bytes: usize = 256 * 1024 * 1024,
};
pub const Diagnostic = struct {
    offset: u64 = 0,
    record: u8 = 0,
    topic: [128]u8 = @splat(0),
    instance: u8 = 0,
    field: [128]u8 = @splat(0),

    pub fn setField(self: *Diagnostic, name: []const u8) void {
        self.field = @splat(0);
        @memcpy(self.field[0..@min(name.len, 127)], name[0..@min(name.len, 127)]);
    }
    pub fn setTopic(self: *Diagnostic, name: []const u8, instance: u8) void {
        self.topic = @splat(0);
        @memcpy(self.topic[0..@min(name.len, 127)], name[0..@min(name.len, 127)]);
        self.instance = instance;
    }
    pub fn formatMessage(self: Diagnostic, path: []const u8, err: anyerror, buffer: *[512:0]u8) void {
        _ = std.mem.printSentinel(buffer, "{s}: byte {d}, record {d}, topic '{s}'/{d}, field '{s}': {s}", .{ path, self.offset, self.record, std.mem.sliceTo(&self.topic, 0), self.instance, std.mem.sliceTo(&self.field, 0), @errorName(err) }, 0) catch {
            _ = std.mem.printSentinel(buffer, "ULog byte {d}: {s} (diagnostic too long)", .{ self.offset, @errorName(err) }, 0) catch unreachable;
        };
    }
};
pub const Primitive = enum {
    int8_t,
    uint8_t,
    int16_t,
    uint16_t,
    int32_t,
    uint32_t,
    int64_t,
    uint64_t,
    float,
    double,
    bool,
    char,
    pub fn width(self: Primitive) usize {
        return switch (self) {
            .int8_t, .uint8_t, .bool, .char => 1,
            .int16_t, .uint16_t => 2,
            .int32_t, .uint32_t, .float => 4,
            .int64_t, .uint64_t, .double => 8,
        };
    }
};
pub const Field = struct {
    name: []const u8,
    type_name: []const u8,
    primitive: ?Primitive,
    /// null denotes a scalar, including a scalar nested type.
    array: ?usize,
    offset: usize = 0,
};
pub const Layout = struct { size: usize, minimum: usize };
pub const Schema = struct {
    name: []const u8,
    definition: []const u8,
    fields: []Field,
    layout: ?Layout = null,
    resolving: bool = false,
    failure: ?anyerror = null,
};
pub const Topic = struct {
    name: []const u8,
    multi_id: u8,
    schema_id: ?usize = null,
    subscription_ids: std.ArrayList(u16) = .empty,
    records: u64 = 0,
    first_timestamp: ?u64 = null,
    last_timestamp: ?u64 = null,
    layout_failure: ?anyerror = null,
};
pub const Subscription = struct { msg_id: u16, topic: usize, active: bool = true, records: u64 = 0 };
pub const WarningKind = enum { unknown_version, missing_flags, unknown_record, truncated_tail, unsupported_layout };
pub const Warning = struct { kind: WarningKind, record: u8, offset: u64, occurrences: u64 = 1 };
pub const Identity = struct {
    inode: std.Io.File.INode,
    size: u64,
    mtime: std.Io.Timestamp,
    pub fn fromStat(s: std.Io.File.Stat) Identity {
        return .{ .inode = s.inode, .size = s.size, .mtime = s.mtime };
    }
    pub fn eql(a: Identity, b: Identity) bool {
        return a.inode == b.inode and a.size == b.size and std.meta.eql(a.mtime, b.mtime);
    }
};
pub const Catalog = struct {
    arena: std.heap.ArenaAllocator,
    path: []const u8 = "",
    identity: ?Identity = null,
    limits: Limits,
    version: u8 = 0,
    start_timestamp: u64 = 0,
    schemas: std.ArrayList(Schema) = .empty,
    topics: std.ArrayList(Topic) = .empty,
    subscriptions: std.ArrayList(Subscription) = .empty,
    warnings: std.ArrayList(Warning) = .empty,
    suppressed_warnings: u64 = 0,
    counts: [256]u64 = @splat(0),
    dropout_duration_ms: u64 = 0,
    string_bytes: usize = 0,
    field_count: usize = 0,

    pub fn init(allocator: std.mem.Allocator, limits: Limits) Catalog {
        return .{ .arena = std.heap.ArenaAllocator.init(allocator), .limits = limits };
    }
    pub fn deinit(self: *Catalog) void {
        self.arena.deinit();
        self.* = undefined;
    }
    pub fn own(self: *Catalog, bytes: []const u8) ![]const u8 {
        if (bytes.len > self.limits.string_bytes -| self.string_bytes) return error.StringLimit;
        const result = try self.arena.allocator().dupe(u8, bytes);
        self.string_bytes += bytes.len;
        return result;
    }
    pub fn warn(self: *Catalog, kind: WarningKind, record: u8, offset: u64) !void {
        for (self.warnings.items) |*w| if (w.kind == kind and w.record == record) {
            w.occurrences += 1;
            return;
        };
        if (self.warnings.items.len >= self.limits.warnings) {
            self.suppressed_warnings += 1;
            return;
        }
        try self.warnings.append(self.arena.allocator(), .{ .kind = kind, .record = record, .offset = offset });
    }
    pub fn schemaId(self: *const Catalog, name: []const u8) ?usize {
        for (self.schemas.items, 0..) |s, i| if (std.mem.eql(u8, s.name, name)) return i;
        return null;
    }
};
