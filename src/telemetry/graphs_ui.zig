const std = @import("std");
const c = @import("../c.zig").bindings;
const graphs = @import("graphs.zig");
const plot = @import("plot.zig");
const Ui = @This();

selected: [graphs.groups.len]bool = initialSelection(),
filter: [128:0]u8 = @splat(0),
revision: ?u64 = null,
width: usize = 0,
origin_us: u64 = 0,
show_list: bool = false,
error_message: bool = false,

fn initialSelection() [graphs.groups.len]bool {
    var result: [graphs.groups.len]bool = @splat(false);
    for (graphs.default_selection) |group| result[@backingInt(group)] = true;
    return result;
}

const colors = [_]u32{ 0xff55b9ff, 0xff70df70, 0xff7060ff, 0xffe0a060, 0xff40eaff, 0xffd080e0, 0xffe0e080, 0xffa0a0a0 };

pub fn render(self: *Ui, set: *graphs.Set, a: std.mem.Allocator, revision: u64, origin: u64, cursor: ?f64, seek_video: bool) ?f64 {
    if (c.ImGui_Button(if (self.show_list) "Hide graph selection" else "Choose graphs")) self.show_list = !self.show_list;
    c.ImGui_SameLine();
    c.ImGui_TextUnformatted(if (seek_video) "Shared telemetry time axis | click/drag any graph to seek video" else "Shared telemetry time axis | click/drag any graph to move the position");
    if (self.show_list) {
        _ = c.ImGui_InputText("Filter graphs", &self.filter, self.filter.len, 0);
        if (c.ImGui_Button("Select available")) {
            for (graphs.groups, 0..) |g, i| self.selected[i] = set.count(g) > 0;
        }
        c.ImGui_SameLine();
        if (c.ImGui_Button("Clear selection")) self.selected = @splat(false);
        if (c.ImGui_BeginChild("Graph checkboxes", .{ .x = 0, .y = 145 * fontScale() }, 0, 0)) {
            for (graphs.groups, 0..) |group, i| {
                const title = graphs.title(group);
                if (!graphs.matchesFilter(title, std.mem.sliceTo(&self.filter, 0))) continue;
                const count = set.count(group);
                c.ImGui_BeginDisabled(count == 0);
                _ = c.ImGui_Checkbox(title, &self.selected[i]);
                c.ImGui_EndDisabled();
                c.ImGui_SameLine();
                var buf: [80]u8 = undefined;
                c.ImGui_TextUnformatted(if (count == 0) "(required fields not logged)" else std.mem.printSentinel(&buf, "({d} curves)", .{count}, 0) catch unreachable);
            }
        }
        c.ImGui_EndChild();
    }
    const available = c.ImGui_GetContentRegionAvail();
    const columns = @min(@as(usize, 2048), @max(@as(usize, 1), @as(usize, @intFromFloat(@max(1, available.x - 95 * fontScale())))));
    if (self.revision != revision or self.width != columns or self.origin_us != origin) {
        // Lazy: only selected graphs allocate geometry. Clear stale caches on
        // resize; the graph source transaction owns their lifetime.
        for (set.series.items) |*s| {
            if (s.columns) |old| a.free(old);
            s.columns = null;
        }
        self.revision = revision;
        self.width = columns;
        self.origin_us = origin;
        self.error_message = false;
    }
    var seek: ?f64 = null;
    if (c.ImGui_BeginChild("Selected graphs", .{ .x = 0, .y = 0 }, 0, 0)) {
        var drawn = false;
        const range: plot.Range = .{
            .start = plot.seconds(set.origin_us, origin),
            .end = @max(plot.seconds(set.origin_us, origin) + 0.001, plot.seconds(set.end_us, origin)),
        };
        for (graphs.groups, 0..) |group, i| {
            if (!self.selected[i] or set.count(group) == 0) continue;
            drawn = true;
            c.ImGui_PushIDInt(@intCast(i));
            if (self.drawGroup(set, a, group, origin, range, cursor, seek_video, fontScale())) |t| seek = t;
            c.ImGui_PopID();
        }
        if (!drawn) c.ImGui_TextUnformatted("No available graphs selected. Use Choose graphs to select plots.");
        if (self.error_message) c.ImGui_TextUnformatted("Unable to allocate plot geometry.");
    }
    c.ImGui_EndChild();
    return seek;
}

fn drawGroup(self: *Ui, set: *graphs.Set, a: std.mem.Allocator, group: graphs.Group, origin: u64, range: plot.Range, cursor: ?f64, seek_video: bool, scale: f32) ?f64 {
    c.ImGui_Separator();
    c.ImGui_TextUnformatted(graphs.title(group));
    var color_index: usize = 0;
    var ymin: f32 = 0;
    var ymax: f32 = if (group == .vibration) 12 else 1;
    for (set.series.items) |*s| {
        if (s.group != group or s.samples.items.len == 0) continue;
        const color = colors[color_index % colors.len];
        color_index += 1;
        c.ImGui_TextColored(colorVector(color), "%s", s.label.ptr);
        if (cursor) |t| {
            if (plot.hoverValue(s.samples.items, origin, t, 500_000)) |value| {
                c.ImGui_SameLine();
                c.ImGui_TextColored(colorVector(color), "%.4g", @as(f64, value));
            }
        }
        if (s.columns == null) {
            const cols = a.alloc(plot.Column, self.width) catch {
                self.error_message = true;
                continue;
            };
            plot.reduce(f32, s.samples.items, plot.scalar, origin, range, 500_000, cols);
            s.columns = cols;
        }
        for (s.columns.?) |col| if (col.populated()) {
            ymin = @min(ymin, col.min);
            ymax = @max(ymax, col.max);
        };
    }
    const span = @max(@as(f32, 0.001), ymax - ymin);
    ymax += span * 0.05;
    if (ymin < 0) ymin -= span * 0.05;
    const p = c.ImGui_GetCursorScreenPos();
    const width = @max(1, c.ImGui_GetContentRegionAvail().x - 76 * scale);
    const height: f32 = 175 * scale;
    const left: c.ImVec2 = .{ .x = p.x + 62 * scale, .y = p.y };
    const right: c.ImVec2 = .{ .x = left.x + width, .y = p.y + height };
    const draw = c.ImGui_GetWindowDrawList();
    c.ImDrawList_AddRectFilled(draw, left, right, 0xff20252a);
    if (group == .vibration) {
        const limits = [_]f32{ 0, 4.905, 9.81, ymax };
        const bands = [_]u32{ 0xff283d28, 0xff25435b, 0xff29294d };
        for (bands, 0..) |color, i| {
            c.ImDrawList_AddRectFilled(draw, .{ .x = left.x, .y = yPixel(@min(ymax, limits[i + 1]), ymin, ymax, right.y, height) }, .{ .x = right.x, .y = yPixel(limits[i], ymin, ymax, right.y, height) }, color);
        }
    }
    var buffer: [100]u8 = undefined;
    for (0..5) |i| {
        const f: f32 = @as(f32, @floatFromInt(i)) / 4;
        const y = right.y - height * f;
        c.ImDrawList_AddLine(draw, .{ .x = left.x, .y = y }, .{ .x = right.x, .y = y }, 0xff555555);
        c.ImDrawList_AddText(draw, .{ .x = p.x, .y = y - 7 * scale }, 0xffdddddd, std.mem.printSentinel(&buffer, "{d:.2}", .{ymin + (ymax - ymin) * f}, 0) catch unreachable);
        c.ImDrawList_AddText(draw, .{ .x = @min(left.x + width * f, right.x - 65 * scale), .y = right.y + 6 }, 0xffdddddd, std.mem.printSentinel(&buffer, "{d:.1}s", .{range.time(f)}, 0) catch unreachable);
    }
    c.ImDrawList_PushClipRect(draw, left, right, true);
    color_index = 0;
    for (set.series.items) |s| {
        if (s.group != group or s.samples.items.len == 0) continue;
        const color = colors[color_index % colors.len];
        color_index += 1;
        const cols = s.columns orelse continue;
        var previous: ?c.ImVec2 = null;
        for (cols, 0..) |col, i| {
            if (col.gap) previous = null;
            if (!col.populated()) continue;
            const x = left.x + (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(cols.len)) * width;
            const point: c.ImVec2 = .{ .x = x, .y = yPixel(col.first, ymin, ymax, right.y, height) };
            if (previous) |old| {
                if (s.step) {
                    const elbow: c.ImVec2 = .{ .x = x, .y = old.y };
                    c.ImDrawList_AddLine(draw, old, elbow, color);
                    c.ImDrawList_AddLine(draw, elbow, point, color);
                } else c.ImDrawList_AddLine(draw, old, point, color);
            }
            c.ImDrawList_AddLine(draw, .{ .x = x, .y = yPixel(col.min, ymin, ymax, right.y, height) }, .{ .x = x, .y = yPixel(col.max, ymin, ymax, right.y, height) }, color);
            if (col.min == col.max) c.ImDrawList_AddCircleFilled(draw, point, scale, color, 4);
            previous = .{ .x = x, .y = yPixel(col.last, ymin, ymax, right.y, height) };
        }
    }
    if (cursor) |t| {
        const f = range.fraction(t);
        if (f >= 0 and f <= 1) {
            const x = left.x + @as(f32, @floatCast(f)) * width;
            c.ImDrawList_AddLine(draw, .{ .x = x, .y = left.y }, .{ .x = x, .y = right.y }, 0xffffffff);
        }
    }
    c.ImDrawList_PopClipRect(draw);
    c.ImGui_SetCursorScreenPos(left);
    _ = c.ImGui_InvisibleButton("##seek", .{ .x = width, .y = height }, 0);
    const time = range.time((c.ImGui_GetIO().*.MousePos.x - left.x) / width);
    if (c.ImGui_IsItemHovered(0) and c.ImGui_BeginTooltip()) {
        c.ImGui_Text("Telemetry %.3f s", time);
        c.ImGui_Separator();
        color_index = 0;
        for (set.series.items) |s| {
            if (s.group != group or s.samples.items.len == 0) continue;
            const color = colors[color_index % colors.len];
            color_index += 1;
            if (plot.hoverValue(s.samples.items, origin, time, 500_000)) |value| {
                c.ImGui_TextColored(colorVector(color), "%s: %.9g", s.label.ptr, @as(f64, value));
            }
        }
        c.ImGui_TextUnformatted(if (seek_video) "Click/drag to seek video" else "Click/drag to move the position");
        c.ImGui_EndTooltip();
    }
    const seek = if (c.ImGui_IsItemActive() and c.ImGui_IsMouseDown(0)) time else null;
    c.ImGui_SetCursorScreenPos(.{ .x = p.x, .y = right.y + 30 * scale });
    c.ImGui_Dummy(.{ .x = 0, .y = 0 });
    return seek;
}

/// Whole-UI scale as applied to fonts; graph geometry follows it so plots and
/// labels stay proportioned at any zoom level.
fn fontScale() f32 {
    return c.ImGui_GetStyle().*.FontScaleMain;
}

fn yPixel(value: f32, min: f32, max: f32, bottom: f32, height: f32) f32 {
    return bottom - @as(f32, @floatCast((@as(f64, value) - min) / (@as(f64, max) - min))) * height;
}

fn colorVector(color: u32) c.ImVec4 {
    return .{
        .x = @as(f32, @floatFromInt(color & 255)) / 255,
        .y = @as(f32, @floatFromInt((color >> 8) & 255)) / 255,
        .z = @as(f32, @floatFromInt((color >> 16) & 255)) / 255,
        .w = 1,
    };
}
