//! Draws the export HUD into an ImDrawList. A pure function of its input:
//! no windows, no ImGui layout state, no time and no allocation. Geometry,
//! colors and text come from hud_layout.zig.
const std = @import("std");
const c = @import("../c.zig").bindings;
const types = @import("../telemetry/types.zig");
const horizon = @import("../telemetry/horizon.zig");
const L = @import("hud_layout.zig");

pub const Rect = L.Rect;
pub const PathView = L.PathView;

pub const Frame = struct {
    snapshot: types.Snapshot,
    /// Video position + offset in seconds (log time relative to the origin); null hides it.
    log_time_s: ?f64,
    /// The GPS path projected into the minimap box once per export; null hides
    /// the minimap (no position stream or no valid sample).
    path: ?*const PathView = null,
    /// Telemetry target time (µs), splitting the path into flown and ahead.
    target_us: ?u64 = null,
};

const ttf = @embedFile("fonts/DejaVuSans-Bold.ttf");

pub fn loadFont(atlas: *c.ImFontAtlas) !*c.ImFont {
    // dcimgui has no ImFontConfig constructor, so no config is passed (null).
    // Without one the atlas takes ownership and frees the data with IM_FREE,
    // so a copy made through ImGui's allocator goes in; the @embedFile memory
    // is never handed to the atlas.
    const copy: [*]u8 = @ptrCast(c.ImGui_MemAlloc(ttf.len) orelse return error.OutOfMemory);
    @memcpy(copy[0..ttf.len], ttf);
    return c.ImFontAtlas_AddFontFromMemoryTTF(atlas, copy, @intCast(ttf.len), 32, null, null) orelse error.FontLoadFailed;
}

const Ctx = struct {
    dl: *c.ImDrawList,
    font: *c.ImFont,
    l: L.Layout,

    fn v(p: L.Point) c.ImVec2 {
        return .{ .x = p.x, .y = p.y };
    }

    fn textSize(self: Ctx, size: f32, t: []const u8) c.ImVec2 {
        return c.ImFont_CalcTextSizeAEx(self.font, size, std.math.floatMax(f32), 0, t.ptr, t.ptr + t.len, null);
    }

    /// Every text is drawn twice: a shadow, then the text.
    fn text(self: Ctx, size: f32, x: f32, y: f32, color: u32, t: []const u8) void {
        if (t.len == 0) return;
        const o = self.l.s(L.shadow_offset);
        c.ImDrawList_AddTextImFontPtrEx(self.dl, self.font, size, .{ .x = x + o, .y = y + o }, L.colors.shadow, t.ptr, t.ptr + t.len, 0, null);
        c.ImDrawList_AddTextImFontPtrEx(self.dl, self.font, size, .{ .x = x, .y = y }, color, t.ptr, t.ptr + t.len, 0, null);
    }

    fn textRight(self: Ctx, size: f32, right: f32, y: f32, color: u32, t: []const u8) void {
        self.text(size, right - self.textSize(size, t).x, y, color, t);
    }

    fn textCentered(self: Ctx, size: f32, center_x: f32, y: f32, color: u32, t: []const u8) void {
        self.text(size, center_x - self.textSize(size, t).x / 2, y, color, t);
    }

    fn panel(self: Ctx, r: L.Rect, rounding: f32) void {
        const a: c.ImVec2 = .{ .x = r.x, .y = r.y };
        const b: c.ImVec2 = .{ .x = r.right(), .y = r.bottom() };
        c.ImDrawList_AddRectFilledEx(self.dl, a, b, L.colors.panel_bg, rounding, 0);
        c.ImDrawList_AddRectEx(self.dl, a, b, L.colors.panel_border, rounding, self.l.s(L.border_thickness), 0);
    }
};

pub fn draw(dl: *c.ImDrawList, font: *c.ImFont, rect: L.Rect, frame: Frame) void {
    const ctx: Ctx = .{ .dl = dl, .font = font, .l = L.compute(rect) };
    const snap = frame.snapshot;
    drawMode(ctx, snap.flight_mode);
    drawLogTime(ctx, frame.log_time_s);
    drawBattery(ctx, snap.battery);
    if (frame.path) |view| drawMinimap(ctx, view, frame.target_us, snap.position);
    drawSpeeds(ctx, snap.airspeed, snap.ground_speed);
    drawAltitude(ctx, snap.altitude);
    drawHorizon(ctx, snap.attitude);
    drawSticks(ctx, snap.sticks);
}

fn drawMode(ctx: Ctx, r: types.Result(types.FlightMode)) void {
    if (L.visibility(types.FlightMode, r) == .hidden) return;
    const l = ctx.l;
    var buf: [64]u8 = undefined;
    const m = L.formatMode(&buf, r);
    const size = l.font.mode;
    const width = @min(ctx.textSize(size, m.text).x + 2 * l.s(L.mode_padding_x), l.mode.w);
    const pill: L.Rect = .{ .x = l.mode.x, .y = l.mode.y, .w = width, .h = l.mode.h };
    ctx.panel(pill, pill.h / 2);
    const x = pill.x + l.s(L.mode_padding_x);
    const y = pill.y + (pill.h - size) / 2;
    const name = m.text[0..m.name_len];
    ctx.text(size, x, y, if (r == .available) L.colors.value else L.colors.unavailable, name);
    if (m.armed) |armed| {
        ctx.text(size, x + ctx.textSize(size, name).x, y, if (armed) L.colors.armed else L.colors.disarmed, m.text[m.name_len..]);
    }
}

fn drawLogTime(ctx: Ctx, seconds: ?f64) void {
    var buf: [32]u8 = undefined;
    ctx.textCentered(ctx.l.font.time, ctx.l.log_time_center_x, ctx.l.log_time_y, L.colors.value, L.formatLogTime(&buf, seconds));
}

fn drawBattery(ctx: Ctx, r: types.Result(types.Battery)) void {
    if (L.visibility(types.Battery, r) == .hidden) return;
    const l = ctx.l;
    const p = l.battery;
    ctx.panel(p, l.s(L.panel_rounding));
    var buf: [96]u8 = undefined;
    const b = L.formatBattery(&buf, r);
    const pad = l.s(L.panel_padding);
    const value_color = if (r == .available) L.colors.value else L.colors.unavailable;
    ctx.text(l.font.battery, p.x + pad, p.y + l.s(L.battery_row1_y), value_color, b.percent);
    if (b.fraction) |fraction| {
        const x0 = p.x + l.s(L.battery_bar_x);
        const x1 = p.right() - pad;
        const y0 = p.y + l.s(L.battery_bar_y);
        const y1 = y0 + l.s(L.battery_bar_height);
        const color = switch (b.level) {
            .ok => L.colors.battery_ok,
            .low => L.colors.battery_low,
            .critical, .unknown => L.colors.battery_critical,
        };
        c.ImDrawList_AddRectFilled(ctx.dl, .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y1 }, L.colors.battery_bar_track);
        if (fraction > 0) c.ImDrawList_AddRectFilled(ctx.dl, .{ .x = x0, .y = y0 }, .{ .x = x0 + (x1 - x0) * fraction, .y = y1 }, color);
    }
    ctx.text(l.font.secondary, p.x + pad, p.y + l.s(L.battery_row2_y), if (r == .available) L.colors.label else L.colors.unavailable, b.detail);
}

fn drawMinimap(ctx: Ctx, view: *const PathView, target_us: ?u64, current: types.Result(types.Position)) void {
    const l = ctx.l;
    const p = l.minimap;
    ctx.panel(p, l.s(L.panel_rounding));
    const flown = view.flownCount(target_us);
    const t = l.s(L.minimap_line_thickness);
    var previous: ?L.Point = null;
    for (view.points, 0..) |point, i| {
        if (std.math.isNan(point.x)) {
            previous = null;
            continue;
        }
        if (previous) |old| {
            const color = if (i < flown) L.colors.path_flown else L.colors.path_ahead;
            c.ImDrawList_AddLineEx(ctx.dl, Ctx.v(old), Ctx.v(point), color, t, 0);
        }
        previous = point;
    }
    const pad = l.s(L.panel_padding);
    ctx.text(l.font.label, p.x + pad, p.y + pad / 2, L.colors.label, "N");
    // Only a usable current sample gets a dot; otherwise the path stays alone.
    if (current == .available) {
        const dot = Ctx.v(L.minimapPoint(p, view.bounds, current.available, l.unit));
        const r = l.s(L.minimap_dot_radius);
        c.ImDrawList_AddCircleFilled(ctx.dl, dot, r + l.s(L.border_thickness), L.colors.dot_outline, 20);
        c.ImDrawList_AddCircleFilled(ctx.dl, dot, r, L.colors.accent, 20);
    }
}

fn drawSpeeds(ctx: Ctx, ias: types.Result(f32), gs: types.Result(f32)) void {
    const show_ias = L.visibility(f32, ias) != .hidden;
    const show_gs = L.visibility(f32, gs) != .hidden;
    if (!show_ias and !show_gs) return;
    const l = ctx.l;
    const p = l.speeds;
    ctx.panel(p, l.s(L.panel_rounding));
    const pad = l.s(L.panel_padding);
    var buf: [32]u8 = undefined;
    if (show_ias) {
        ctx.text(l.font.label, p.x + pad, p.y + pad, L.colors.label, "IAS");
        const value = L.formatSpeed(&buf, ias);
        const vy = p.y + l.s(L.speeds_value_y);
        ctx.text(l.font.value, p.x + pad, vy, if (ias == .available) L.colors.value else L.colors.unavailable, value);
        const unit_x = p.x + pad + ctx.textSize(l.font.value, value).x + l.s(L.unit_gap);
        ctx.text(l.font.label, unit_x, vy + l.font.value - l.font.label * 1.25, L.colors.label, "m/s");
    }
    if (show_gs) {
        var line: [48]u8 = undefined;
        const row = std.mem.print(&line, "GS {s} m/s", .{L.formatSpeed(&buf, gs)}) catch "GS";
        ctx.text(l.font.secondary, p.x + pad, p.y + l.s(L.secondary_row_y), if (gs == .available) L.colors.value else L.colors.unavailable, row);
    }
}

fn drawAltitude(ctx: Ctx, r: types.Result(types.Altitude)) void {
    if (L.visibility(types.Altitude, r) == .hidden) return;
    const l = ctx.l;
    const p = l.altitude;
    ctx.panel(p, l.s(L.panel_rounding));
    const pad = l.s(L.panel_padding);
    const right = p.right() - pad;
    ctx.textRight(l.font.label, right, p.y + pad, L.colors.label, "ALT");
    var buf: [64]u8 = undefined;
    const a = L.formatAltitude(&buf, r);
    const vy = p.y + l.s(L.speeds_value_y);
    const unit_w = ctx.textSize(l.font.label, "m").x;
    ctx.text(l.font.label, right - unit_w, vy + l.font.value - l.font.label * 1.25, L.colors.label, "m");
    ctx.textRight(l.font.value, right - unit_w - l.s(L.unit_gap), vy, if (r == .available) L.colors.value else L.colors.unavailable, a.value);
    ctx.textRight(l.font.label, right, p.y + l.s(L.secondary_row_y), L.colors.label, a.detail);
}

fn drawHorizon(ctx: Ctx, r: types.Result(types.Attitude)) void {
    if (L.visibility(types.Attitude, r) == .hidden) return;
    const l = ctx.l;
    const box = l.horizon;
    const a: c.ImVec2 = .{ .x = box.x, .y = box.y };
    const b: c.ImVec2 = .{ .x = box.right(), .y = box.bottom() };
    const k = box.w / horizon.width;
    const center: c.ImVec2 = .{ .x = box.x + box.w / 2, .y = box.y + box.h / 2 };
    switch (r) {
        .available => |att| {
            c.ImDrawList_PushClipRect(ctx.dl, a, b, true);
            c.ImDrawList_AddRectFilled(ctx.dl, a, b, L.colors.sky);
            const ground = horizon.ground(att.roll, att.pitch);
            var points: [8]c.ImVec2 = undefined;
            for (ground.points[0..ground.len], 0..) |p, i| points[i] = Ctx.v(L.horizonPoint(box, p));
            if (ground.len >= 3) c.ImDrawList_AddConvexPolyFilled(ctx.dl, &points, @intCast(ground.len), L.colors.ground, 0);
            const hp = struct {
                fn at(bx: L.Rect, x: f32, y: f32, roll: f32, pitch: f32) c.ImVec2 {
                    return Ctx.v(L.horizonPoint(bx, horizon.transform(.{ .x = x, .y = y }, roll, pitch)));
                }
            }.at;
            c.ImDrawList_AddLineEx(ctx.dl, hp(box, -400, 0, att.roll, att.pitch), hp(box, 400, 0, att.roll, att.pitch), L.colors.value, l.s(L.horizon_line_thickness), 0);
            for (L.ladder_degrees) |deg| {
                const y = -deg * horizon.pixels_per_degree;
                c.ImDrawList_AddLineEx(ctx.dl, hp(box, -L.ladder_half_width, y, att.roll, att.pitch), hp(box, L.ladder_half_width, y, att.roll, att.pitch), L.colors.label, l.s(L.ladder_line_thickness), 0);
            }
            // Bank pointer rotates with roll; the aircraft symbol is fixed.
            var pointer = [_]c.ImVec2{
                hp(box, 0, L.bank_pointer_tip_y, att.roll, 0),
                hp(box, L.bank_pointer_half_width, L.bank_pointer_base_y, att.roll, 0),
                hp(box, -L.bank_pointer_half_width, L.bank_pointer_base_y, att.roll, 0),
            };
            c.ImDrawList_AddConvexPolyFilled(ctx.dl, &pointer, pointer.len, L.colors.accent, 0);
            const hh = L.aircraft_bar_half_height * k;
            c.ImDrawList_AddRectFilled(ctx.dl, .{ .x = center.x - L.aircraft_bar_outer * k, .y = center.y - hh }, .{ .x = center.x - L.aircraft_bar_inner * k, .y = center.y + hh }, L.colors.accent);
            c.ImDrawList_AddRectFilled(ctx.dl, .{ .x = center.x + L.aircraft_bar_inner * k, .y = center.y - hh }, .{ .x = center.x + L.aircraft_bar_outer * k, .y = center.y + hh }, L.colors.accent);
            c.ImDrawList_AddCircleFilled(ctx.dl, center, L.aircraft_dot_radius * k, L.colors.accent, 16);
            c.ImDrawList_PopClipRect(ctx.dl);
        },
        .unavailable => {
            c.ImDrawList_AddRectFilled(ctx.dl, a, b, L.colors.horizon_unavailable);
            ctx.textCentered(l.font.value, center.x, center.y - l.font.value / 2, L.colors.unavailable, L.dash);
        },
    }
    c.ImDrawList_AddRectEx(ctx.dl, a, b, L.colors.panel_border, 0, l.s(L.border_thickness), 0);
    var buf: [32]u8 = undefined;
    ctx.textCentered(l.font.secondary, l.heading_center_x, l.heading_y, if (r == .available) L.colors.value else L.colors.unavailable, L.formatHeading(&buf, r));
}

fn drawSticks(ctx: Ctx, r: types.Result(types.Sticks)) void {
    if (L.visibility(types.Sticks, r) == .hidden) return;
    const l = ctx.l;
    // Mode 2: left = yaw/throttle (throttle 0..1 -> -1..1), right = roll/pitch.
    const dots: ?[2]L.Point = switch (r) {
        .available => |s| .{ L.stickDot(l.stick_left, s.yaw, 2 * s.throttle - 1), L.stickDot(l.stick_right, s.roll, s.pitch) },
        .unavailable => null,
    };
    ctx.textCentered(l.font.stick_label, l.stick_left.x + l.stick_left.w / 2, l.stick_label_y, L.colors.label, "THR/YAW");
    ctx.textCentered(l.font.stick_label, l.stick_right.x + l.stick_right.w / 2, l.stick_label_y, L.colors.label, "PIT/ROL");
    for ([_]L.Rect{ l.stick_left, l.stick_right }, 0..) |box, i| {
        ctx.panel(box, l.s(L.panel_rounding));
        const cx = box.x + box.w / 2;
        const cy = box.y + box.h / 2;
        const t = l.s(L.stick_line_thickness);
        const inset = l.s(L.panel_padding);
        c.ImDrawList_AddLineEx(ctx.dl, .{ .x = cx, .y = box.y + inset }, .{ .x = cx, .y = box.bottom() - inset }, L.colors.stick_cross, t, 0);
        c.ImDrawList_AddLineEx(ctx.dl, .{ .x = box.x + inset, .y = cy }, .{ .x = box.right() - inset, .y = cy }, L.colors.stick_cross, t, 0);
        if (dots) |d| c.ImDrawList_AddCircleFilled(ctx.dl, Ctx.v(d[i]), l.s(L.stick_dot_radius), L.colors.accent, 20);
    }
}
