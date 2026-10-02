const std = @import("std");
const t = @import("types.zig");
const schema = @import("schema.zig");
const decode = @import("decode.zig");

pub const magic = "ULog\x01\x12\x35";
pub const Noop = struct {
    pub fn data(_: *@This(), _: *t.Catalog, _: usize, _: []const u8, _: *t.Diagnostic) !void {}
};

/// Consumer borrows one payload until data() returns. No record index is retained.
pub fn scan(reader: *std.Io.Reader, c: *t.Catalog, consumer: anytype, d: *t.Diagnostic) !void {
    if (c.limits.scanned_bytes < 16) return error.ScannedByteLimit;
    var header: [16]u8 = undefined;
    reader.readSliceAll(&header) catch |err| return if (err == error.EndOfStream) error.PartialHeader else err;
    if (!std.mem.eql(u8, header[0..7], magic)) return error.InvalidMagic;
    c.version = header[7];
    c.start_timestamp = try decode.integer(u64, &header, 8);
    if (c.version > 1) try c.warn(.unknown_version, 0, 7);
    var offset: u64 = 16;
    var flags = false;
    var payload: [65535]u8 = undefined;
    // Fixed direct map bounds memory independently of the number of D records.
    var active: [65536]?usize = @splat(null);
    while (true) {
        d.* = .{ .offset = offset };
        var h: [3]u8 = undefined;
        const n = try reader.readSliceShort(&h);
        if (n == 0) break;
        if (n < 3) {
            try c.warn(.truncated_tail, 0, offset);
            break;
        }
        const len = try decode.integer(u16, &h, 0);
        const kind = h[2];
        d.record = kind;
        if (offset > c.limits.scanned_bytes or @as(u64, len) + 3 > c.limits.scanned_bytes - offset) return error.ScannedByteLimit;
        const p = payload[0..len];
        if (try reader.readSliceShort(p) < len) {
            try c.warn(.truncated_tail, kind, offset);
            break;
        }
        c.counts[kind] += 1;
        switch (kind) {
            'B' => {
                if (offset != 16 or flags or p.len < 40) return error.MalformedFlags;
                flags = true;
                if (p[8] & 1 != 0) return error.UnsupportedAppendedData;
                for (p[8..16]) |bits| if (bits != 0) return error.UnknownIncompatibility;
                // Offsets without DATA_APPENDED are not used or inferred.
            },
            'F' => try schema.add(c, p),
            'A' => {
                if (p.len < 4 or std.mem.indexOfScalar(u8, p[3..], 0) != null) return error.MalformedSubscription;
                const msg_id = try decode.integer(u16, p, 1);
                if (active[msg_id] != null) return error.ConflictingSubscription;
                if (c.subscriptions.items.len >= c.limits.subscriptions) return error.SubscriptionLimit;
                const name = p[3..];
                for (name, 0..) |ch, i| if (!(std.ascii.isAlphabetic(ch) or ch == '_' or (i > 0 and std.ascii.isDigit(ch)))) return error.MalformedSubscription;
                var topic_id: ?usize = null;
                for (c.topics.items, 0..) |topic, i| if (topic.multi_id == p[0] and std.mem.eql(u8, topic.name, name)) {
                    topic_id = i;
                    break;
                };
                if (topic_id == null) {
                    if (c.topics.items.len >= c.limits.topics) return error.TopicLimit;
                    topic_id = c.topics.items.len;
                    try c.topics.append(c.arena.allocator(), .{ .name = try c.own(name), .multi_id = p[0] });
                }
                const topic = &c.topics.items[topic_id.?];
                d.setTopic(topic.name, topic.multi_id);
                if (std.mem.indexOfScalar(u16, topic.subscription_ids.items, msg_id) == null) try topic.subscription_ids.append(c.arena.allocator(), msg_id);
                active[msg_id] = c.subscriptions.items.len;
                try c.subscriptions.append(c.arena.allocator(), .{ .msg_id = msg_id, .topic = topic_id.? });
            },
            'R' => {
                if (p.len != 2) return error.MalformedRemoval;
                const id = try decode.integer(u16, p, 0);
                const sub = active[id] orelse return error.OrphanRemoval;
                c.subscriptions.items[sub].active = false;
                active[id] = null;
            },
            'D' => {
                if (p.len < 2) return error.MalformedData;
                const sub_id = active[try decode.integer(u16, p, 0)] orelse return error.OrphanData;
                const sub = &c.subscriptions.items[sub_id];
                sub.records += 1;
                const topic = &c.topics.items[sub.topic];
                topic.records += 1;
                d.setTopic(topic.name, topic.multi_id);
                topic.schema_id = topic.schema_id orelse c.schemaId(topic.name) orelse return error.MissingTopicSchema;
                const layout = schema.resolveLayout(c, topic.schema_id.?) catch |err| blk: {
                    if (err == error.NestingLimit or err == error.Overflow) return err;
                    topic.layout_failure = err;
                    try c.warn(.unsupported_layout, 'D', offset);
                    break :blk null;
                };
                if (layout) |l| {
                    // Structural corruption is fatal even in an unrelated known layout.
                    try decode.validatePayload(l, p[2..]);
                    const f = schema.findField(c, topic.schema_id.?, "timestamp") catch null;
                    if (f) |field| {
                        const time = decode.timestamp(p[2..], field) catch null;
                        if (time) |v| {
                            topic.first_timestamp = @min(topic.first_timestamp orelse v, v);
                            topic.last_timestamp = @max(topic.last_timestamp orelse v, v);
                        }
                    }
                }
                try consumer.data(c, sub.topic, p[2..], d);
            },
            'I', 'P', 'M', 'Q' => {
                const prefix: usize = if (kind == 'M' or kind == 'Q') 1 else 0;
                if (p.len < prefix + 1) return error.ShortMetadata;
                const key_len: usize = p[prefix];
                if (key_len == 0 or key_len > p.len - prefix - 1) return error.MalformedMetadata;
                const key = p[prefix + 1 .. prefix + 1 + key_len];
                const space = std.mem.indexOfScalar(u8, key, ' ') orelse return error.MalformedMetadata;
                if (space == 0 or space + 1 == key.len or std.mem.indexOfScalar(u8, key, 0) != null) return error.MalformedMetadata;
                const value = p[prefix + 1 + key_len ..];
                if (std.meta.stringToEnum(t.Primitive, key[0..space])) |primitive| {
                    if (value.len != primitive.width()) return error.MalformedMetadata;
                    if ((kind == 'P' or kind == 'Q') and primitive != .int32_t and primitive != .float) return error.MalformedMetadata;
                } else if (kind == 'P' or kind == 'Q') return error.MalformedMetadata;
                if (kind == 'M' and p[0] > 1) return error.MalformedMetadata;
            },
            'L' => if (p.len < 9) {
                return error.ShortMetadata;
            },
            'C' => if (p.len < 11) {
                return error.ShortMetadata;
            },
            'S' => {
                if (p.len != 8 or !std.mem.eql(u8, p, "\x2f\x73\x13\x20\x25\x0c\xbb\x12")) return error.MalformedSync;
            },
            'O' => {
                if (p.len != 2) return error.ShortMetadata;
                c.dropout_duration_ms += try decode.integer(u16, p, 0);
            },
            else => try c.warn(.unknown_record, kind, offset),
        }
        offset += 3 + @as(u64, len);
    }
    if (!flags) try c.warn(.missing_flags, 'B', 16);
    for (c.topics.items) |*topic| {
        topic.schema_id = c.schemaId(topic.name) orelse return error.MissingTopicSchema;
        _ = schema.resolveLayout(c, topic.schema_id.?) catch |err| {
            if (err == error.NestingLimit or err == error.Overflow) return err;
            topic.layout_failure = err;
            try c.warn(.unsupported_layout, 'F', offset);
            continue;
        };
    }
}

pub fn scanFile(io: std.Io, allocator: std.mem.Allocator, path: []const u8, limits: t.Limits, expected: ?t.Identity, consumer: anytype, d: *t.Diagnostic) !t.Catalog {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    const identity = t.Identity.fromStat(try file.stat(io));
    if (expected) |e| if (!e.eql(identity)) return error.FileChanged;
    if (identity.size > limits.scanned_bytes) return error.ScannedByteLimit;
    var c = t.Catalog.init(allocator, limits);
    errdefer c.deinit();
    c.path = try c.own(path);
    c.identity = identity;
    var buffer: [65536]u8 = undefined;
    var r = file.readerStreaming(io, &buffer);
    try scan(&r.interface, &c, consumer, d);
    if (!identity.eql(t.Identity.fromStat(try file.stat(io)))) return error.FileChanged;
    return c;
}
