//! Repository-local native ULog facade. Catalog metadata is arena-owned;
//! consumers may only borrow framed payloads during their callback.
const std = @import("std");
pub const types = @import("ulog/types.zig");
pub const schema = @import("ulog/schema.zig");
pub const decode = @import("ulog/decode.zig");
pub const reader = @import("ulog/reader.zig");
pub const Catalog = types.Catalog;
pub const Limits = types.Limits;
pub const Diagnostic = types.Diagnostic;
pub fn inspect(io: std.Io, allocator: std.mem.Allocator, path: []const u8, limits: Limits, diagnostic: *Diagnostic) !Catalog {
    var consumer: reader.Noop = .{};
    return reader.scanFile(io, allocator, path, limits, null, &consumer, diagnostic);
}
