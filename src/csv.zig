//! Bounded, unquoted numeric CSV reader. Cells borrow the input buffer.
const std = @import("std");

pub const Diagnostic = struct {
    line: usize = 1,
    column: []const u8 = "",
};

pub const Reader = struct {
    lines: std.mem.SplitIterator(u8, .scalar),
    line: usize = 0,
    headers: [128][]const u8 = undefined,
    cells: [128][]const u8 = undefined,
    width: usize = 0,

    pub fn init(bytes: []const u8, diagnostic: *Diagnostic) !Reader {
        const input = if (std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) bytes[3..] else bytes;
        var self: Reader = .{ .lines = std.mem.splitScalar(u8, input, '\n') };
        const header = self.lines.next() orelse return error.EmptyCsv;
        self.line = 1;
        self.width = try split(header, &self.headers);
        for (self.headers[0..self.width], 0..) |name, i| {
            diagnostic.column = name;
            if (name.len == 0) return error.EmptyHeader;
            for (self.headers[0..i]) |previous| {
                if (std.mem.eql(u8, previous, name)) return error.DuplicateHeader;
            }
        }
        diagnostic.column = "";
        return self;
    }

    pub fn column(self: *const Reader, name: []const u8, diagnostic: *Diagnostic) !usize {
        diagnostic.column = name;
        for (self.headers[0..self.width], 0..) |header, i| {
            if (std.mem.eql(u8, header, name)) return i;
        }
        return error.MissingColumn;
    }

    pub fn next(self: *Reader, diagnostic: *Diagnostic) !?[]const []const u8 {
        const line = self.lines.next() orelse return null;
        self.line += 1;
        diagnostic.* = .{ .line = self.line };
        // Only the trailing empty record introduced by a final newline is ignored.
        if (line.len == 0 and self.lines.peek() == null) return null;
        const width = try split(line, &self.cells);
        if (width != self.width) return error.RowWidthMismatch;
        return self.cells[0..width];
    }
};

fn split(line: []const u8, output: *[128][]const u8) !usize {
    if (line.len > 64 * 1024) return error.RecordTooLong;
    if (std.mem.indexOfScalar(u8, line, '"') != null) return error.QuotedCsvUnsupported;
    var cells = std.mem.splitScalar(u8, std.mem.trimEnd(u8, line, "\r"), ',');
    var count: usize = 0;
    while (cells.next()) |cell| {
        if (count == output.len) return error.TooManyColumns;
        output[count] = std.mem.trim(u8, cell, " \t");
        count += 1;
    }
    return count;
}

test "BOM CRLF and final row without newline" {
    var d: Diagnostic = .{};
    var r = try Reader.init("\xef\xbb\xbftimestamp,value\r\n1,2", &d);
    try std.testing.expectEqual(@as(usize, 1), try r.column("value", &d));
    try std.testing.expectEqualStrings("2", (try r.next(&d)).?[1]);
    try std.testing.expect((try r.next(&d)) == null);
}

test "reject duplicate headers, quotes and wrong width" {
    var d: Diagnostic = .{};
    try std.testing.expectError(error.DuplicateHeader, Reader.init("a,a", &d));
    try std.testing.expectError(error.QuotedCsvUnsupported, Reader.init("\"a\"", &d));
    var r = try Reader.init("a,b\n1", &d);
    try std.testing.expectError(error.RowWidthMismatch, r.next(&d));
}
