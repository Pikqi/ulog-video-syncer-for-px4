//! Reusable scalar time-series widget. The caller supplies data, labels, color,
//! reference bands, and a telemetry-time cursor; returned times request a seek.
const std = @import("std");
const c = @import("../c.zig").bindings;
const plot = @import("plot.zig");
const types = @import("types.zig");
const Widget = @This();

columns: [2048]plot.Column = undefined,
revision: ?u64 = null,
count: usize = 0,
range: plot.Range = .{ .start = 0, .end = 1 },
y_max: f32 = 1,

pub const Band = struct { upper: f32, color: u32 };
pub const Options = struct {
    label: [:0]const u8,
    color: u32 = 0xff55b9ff,
    minimum_y_max: f32 = 1,
    bands: []const Band = &.{},
};

pub fn draw(self: *Widget, comptime T: type, stream: types.Stream(T), comptime value: fn (T) f32, revision: u64, origin_us: u64, cursor: ?f64, options: Options) ?f64 {
    c.ImGui_TextUnformatted(options.label);
    const p = c.ImGui_GetCursorScreenPos();
    const size = c.ImGui_GetContentRegionAvail();
    const width = @max(1, size.x - 76);
    const height = @max(40, size.y - 32);
    const a: c.ImVec2 = .{ .x = p.x + 62, .y = p.y };
    const b: c.ImVec2 = .{ .x = a.x + width, .y = a.y + height };
    const count = @min(self.columns.len, @max(1, @as(usize, @intFromFloat(width))));
    if (self.revision != revision or self.count != count) {
        self.range.start = plot.seconds(stream.samples[0].timestamp_us, origin_us);
        self.range.end = @max(self.range.start + 0.001, plot.seconds(stream.samples[stream.samples.len - 1].timestamp_us, origin_us));
        plot.reduce(T, stream.samples, value, origin_us, self.range, stream.max_age_us, self.columns[0..count]);
        self.y_max = options.minimum_y_max;
        for (self.columns[0..count]) |col| if (col.populated()) {
            self.y_max = @max(self.y_max, col.max * 1.05);
        };
        self.revision = revision;
        self.count = count;
    }
    const draw_list = c.ImGui_GetWindowDrawList();
    c.ImDrawList_AddRectFilled(draw_list, a, b, 0xff20252a);
    var lower: f32 = 0;
    for (options.bands) |band| {
        const upper = @min(self.y_max, band.upper);
        if (upper > lower) c.ImDrawList_AddRectFilled(draw_list, .{ .x = a.x, .y = b.y - upper / self.y_max * height }, .{ .x = b.x, .y = b.y - lower / self.y_max * height }, band.color);
        lower = upper;
    }
    var buffer: [128]u8 = undefined;
    for (0..5) |i| {
        const f: f32 = @as(f32, @floatFromInt(i)) / 4;
        const y = b.y - height * f;
        c.ImDrawList_AddLine(draw_list, .{ .x = a.x, .y = y }, .{ .x = b.x, .y = y }, 0xff555555);
        c.ImDrawList_AddText(draw_list, .{ .x = p.x, .y = y - 7 }, 0xffdddddd, std.mem.printSentinel(&buffer, "{d:.2}", .{self.y_max * f}, 0) catch unreachable);
        const x = a.x + width * f;
        c.ImDrawList_AddText(draw_list, .{ .x = @min(x, b.x - 65), .y = b.y + 6 }, 0xffdddddd, std.mem.printSentinel(&buffer, "{d:.1}s", .{self.range.time(f)}, 0) catch unreachable);
    }
    c.ImDrawList_PushClipRect(draw_list, a, b, true);
    var previous: ?c.ImVec2 = null;
    for (self.columns[0..count], 0..) |col, i| {
        if (col.gap) previous = null;
        if (!col.populated()) continue;
        const x = a.x + (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(count)) * width;
        const first: c.ImVec2 = .{ .x = x, .y = b.y - col.first / self.y_max * height };
        if (!col.gap) if (previous) |old| c.ImDrawList_AddLine(draw_list, old, first, options.color);
        c.ImDrawList_AddLine(draw_list, .{ .x = x, .y = b.y - col.min / self.y_max * height }, .{ .x = x, .y = b.y - col.max / self.y_max * height }, options.color);
        if (col.min == col.max) c.ImDrawList_AddCircleFilled(draw_list, first, 1, options.color, 4);
        previous = .{ .x = x, .y = b.y - col.last / self.y_max * height };
    }
    if (cursor) |t| {
        const f = self.range.fraction(t);
        if (f >= 0 and f <= 1) {
            const x = a.x + @as(f32, @floatCast(f)) * width;
            c.ImDrawList_AddLine(draw_list, .{ .x = x, .y = a.y }, .{ .x = x, .y = b.y }, 0xffffffff);
        }
    }
    c.ImDrawList_PopClipRect(draw_list);
    c.ImGui_SetCursorScreenPos(a);
    _ = c.ImGui_InvisibleButton("##plot_seek", .{ .x = width, .y = height }, 0);
    const mouse = c.ImGui_GetIO().*.MousePos;
    const hovered = c.ImGui_IsItemHovered(0);
    if (hovered) {
        c.ImGui_SetTooltip("Telemetry %.3f s (click/drag to seek video)", self.range.time((mouse.x - a.x) / width));
    }
    const seek = if (c.ImGui_IsItemActive() and c.ImGui_IsMouseDown(0)) self.range.time((mouse.x - a.x) / width) else null;
    c.ImGui_SetCursorScreenPos(.{ .x = p.x, .y = b.y + 30 });
    c.ImGui_Dummy(.{ .x = 0, .y = 0 });
    return seek;
}
