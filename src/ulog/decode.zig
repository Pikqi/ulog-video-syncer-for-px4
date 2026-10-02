const std = @import("std");
const t = @import("types.zig");

pub fn integer(comptime T: type, bytes: []const u8, offset: usize) !T {
    const width = @sizeOf(T);
    if (offset > bytes.len or width > bytes.len - offset) return error.ShortScalar;
    return std.mem.readInt(T, bytes[offset..][0..width], .little);
}
pub fn timestamp(bytes: []const u8, field: t.Field) !u64 {
    if (field.primitive != .uint64_t or field.array != null) return error.WrongFieldType;
    return integer(u64, bytes, field.offset);
}
pub fn float(bytes: []const u8, field: t.Field) !f32 {
    if (field.primitive != .float or field.array != null) return error.WrongFieldType;
    return @bitCast(try integer(u32, bytes, field.offset));
}
pub fn boolean(bytes: []const u8, field: t.Field) !bool {
    if (field.primitive != .bool or field.array != null) return error.WrongFieldType;
    const flag = try integer(u8, bytes, field.offset);
    if (flag > 1) return error.InvalidValidityFlag;
    return flag == 1;
}
pub fn validatePayload(layout: t.Layout, bytes: []const u8) !void {
    if (bytes.len < layout.minimum or bytes.len > layout.size) return error.WrongPayloadLength;
}
