const std = @import("std");
const t = @import("types.zig");

fn identifier(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s, 0..) |c, i| if (!(std.ascii.isAlphabetic(c) or c == '_' or (i > 0 and std.ascii.isDigit(c)))) return false;
    return true;
}

pub fn add(catalog: *t.Catalog, definition: []const u8) !void {
    const colon = std.mem.findScalar(u8, definition, ':') orelse return error.MalformedFormat;
    const name = definition[0..colon];
    if (!identifier(name)) return error.MalformedFormat;
    if (catalog.schemaId(name)) |id| {
        if (!std.mem.eql(u8, catalog.schemas.items[id].definition, definition)) return error.ConflictingSchema;
        return;
    }
    if (catalog.schemas.items.len >= catalog.limits.schemas) return error.SchemaLimit;
    const owned = try catalog.own(definition);
    var fields: std.ArrayList(t.Field) = .empty;
    const a = catalog.arena.allocator();
    var parts = std.mem.splitScalar(u8, owned[colon + 1 ..], ';');
    while (parts.next()) |part| {
        if (part.len == 0) {
            if (parts.peek() != null) return error.MalformedFormat;
            continue;
        }
        const space = std.mem.findScalar(u8, part, ' ') orelse return error.MalformedFormat;
        const field_name = part[space + 1 ..];
        if (!identifier(field_name)) return error.MalformedFormat;
        for (fields.items) |f| if (std.mem.eql(u8, f.name, field_name)) return error.DuplicateField;
        var type_name = part[0..space];
        var array: ?usize = null;
        if (std.mem.findScalar(u8, type_name, '[')) |bracket| {
            if (type_name[type_name.len - 1] != ']') return error.MalformedFormat;
            array = std.fmt.parseInt(usize, type_name[bracket + 1 .. type_name.len - 1], 10) catch return error.MalformedFormat;
            if (array.? == 0) return error.MalformedFormat;
            type_name = type_name[0..bracket];
        }
        if (!identifier(type_name)) return error.MalformedFormat;
        if (catalog.field_count >= catalog.limits.fields) return error.FieldLimit;
        catalog.field_count += 1;
        try fields.append(a, .{ .name = field_name, .type_name = type_name, .primitive = std.meta.stringToEnum(t.Primitive, type_name), .array = array });
    }
    if (fields.items.len == 0) return error.MalformedFormat;
    try catalog.schemas.append(a, .{ .name = owned[0..colon], .definition = owned, .fields = try fields.toOwnedSlice(a) });
}

pub fn resolveLayout(c: *t.Catalog, id: usize) anyerror!t.Layout {
    return resolve(c, id, 0);
}
fn resolve(c: *t.Catalog, id: usize, depth: usize) anyerror!t.Layout {
    const s = &c.schemas.items[id];
    if (s.layout) |l| return l;
    if (s.failure) |err| return err;
    if (s.resolving) return error.SchemaCycle;
    if (depth >= c.limits.nesting) return error.NestingLimit;
    s.resolving = true;
    defer s.resolving = false;
    return resolveFields(c, s, depth) catch |err| {
        s.failure = err;
        return err;
    };
}
fn resolveFields(c: *t.Catalog, s: *t.Schema, depth: usize) anyerror!t.Layout {
    var size: usize = 0;
    var minimum: usize = 0;
    for (s.fields) |*f| {
        f.offset = size;
        const width = if (f.primitive) |p| p.width() else (try resolve(c, c.schemaId(f.type_name) orelse return error.MissingType, depth + 1)).size;
        size = try std.math.add(usize, size, try std.math.mul(usize, width, f.array orelse 1));
        if (!std.mem.startsWith(u8, f.name, "_padding")) minimum = size;
    }
    s.layout = .{ .size = size, .minimum = minimum };
    return s.layout.?;
}
pub fn findField(c: *t.Catalog, id: usize, name: []const u8) !t.Field {
    _ = try resolveLayout(c, id);
    for (c.schemas.items[id].fields) |f| if (std.mem.eql(u8, f.name, name)) return f;
    return error.MissingField;
}
pub fn requireField(c: *t.Catalog, id: usize, name: []const u8, primitive: t.Primitive, d: *t.Diagnostic) !t.Field {
    d.setField(name);
    const f = try findField(c, id, name);
    if (f.primitive != primitive or f.array != null) return error.WrongFieldType;
    return f;
}
