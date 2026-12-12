//! Pure HUD geometry, colors and text formatting for the video export. All
//! numbers are 1080p reference values scaled by `u = min(H/1080, W/1920)`;
//! this is the only place the HUD layout is defined. hud.zig only emits
//! ImDrawList primitives from what this file computes.
const std = @import("std");
const types = @import("../telemetry/types.zig");
const horizon = @import("../telemetry/horizon.zig");
const path = @import("../telemetry/path.zig");

pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn right(r: Rect) f32 {
        return r.x + r.w;
    }
    pub fn bottom(r: Rect) f32 {
        return r.y + r.h;
    }
    pub fn overlaps(a: Rect, b: Rect) bool {
        return a.x < b.right() and b.x < a.right() and a.y < b.bottom() and b.y < a.bottom();
    }
    pub fn inside(inner: Rect, outer: Rect) bool {
        return inner.x >= outer.x and inner.y >= outer.y and inner.right() <= outer.right() and inner.bottom() <= outer.bottom();
    }
};

pub const Point = struct { x: f32, y: f32 };

// 1080p reference geometry (section 6.5) --------------------------------------

pub const ref_width: f32 = 1920;
pub const ref_height: f32 = 1080;
pub const margin: f32 = 36;
pub const mode_height: f32 = 52;
pub const mode_padding_x: f32 = 18;
/// Upper bound of the mode pill: the drawn width is text + 2 * padding, capped here.
pub const mode_max_width: f32 = 560;
pub const log_time_offset_y: f32 = 12;
/// Box reserved for the log-time text in the overlap check (centered on x).
pub const log_time_box_width: f32 = 220;
pub const battery_size = Point{ .x = 330, .y = 104 };
/// GPS minimap: right side, below the battery panel, above the altitude panel.
pub const minimap_size = Point{ .x = 330, .y = 200 };
pub const minimap_gap: f32 = 14;
/// Inset of the projected path inside the minimap panel; leaves room for the
/// current-position dot (radius + outline) at the path's extremes.
pub const minimap_padding: f32 = 18;
pub const minimap_line_thickness: f32 = 2;
pub const minimap_dot_radius: f32 = 7;
pub const side_panel_size = Point{ .x = 250, .y = 170 };
/// Speeds and altitude panels are vertically centered on this fraction of H.
pub const side_panel_center_y: f32 = 0.42;
pub const horizon_size = Point{ .x = 360, .y = 240 };
/// Gap between the horizon and the bottom margin (holds the heading text).
pub const horizon_bottom_gap: f32 = 40;
pub const heading_offset_from_bottom: f32 = 34;
/// Box reserved for the heading text in the overlap check (centered on x).
pub const heading_box_width: f32 = 200;
pub const stick_side: f32 = 176;
/// Both sticks sit bottom-left, side by side, this far apart.
pub const stick_gap: f32 = 24;
/// The stick label sits this far above the stick box.
pub const stick_label_gap: f32 = 26;
/// Stick dot travel: radius = this fraction of the box side.
pub const stick_travel: f32 = 0.44;
pub const stick_dot_radius: f32 = 9;

pub const panel_padding: f32 = 14;
pub const panel_rounding: f32 = 12;
pub const border_thickness: f32 = 2;
pub const stick_line_thickness: f32 = 2;
pub const horizon_line_thickness: f32 = 3;
pub const ladder_line_thickness: f32 = 2;
pub const shadow_offset: f32 = 2;

// Inner offsets (1080p, from the panel's top-left corner).
pub const speeds_value_y: f32 = 34;
pub const secondary_row_y: f32 = 128;
pub const unit_gap: f32 = 10;
pub const battery_row1_y: f32 = 12;
pub const battery_row2_y: f32 = 60;
pub const battery_bar_x: f32 = 116;
pub const battery_bar_height: f32 = 24;
pub const battery_bar_y: f32 = 18;

// Horizon details, in horizon.zig units (the 300x200 box), scaled by k.
pub const ladder_degrees = [_]f32{ -20, -10, 10, 20 };
pub const ladder_half_width: f32 = 30;
pub const aircraft_bar_inner: f32 = 15;
pub const aircraft_bar_outer: f32 = 55;
pub const aircraft_bar_half_height: f32 = 2;
pub const aircraft_dot_radius: f32 = 3;
/// Bank pointer triangle: tip and base y (negative is up) and base half width.
pub const bank_pointer_tip_y: f32 = -88;
pub const bank_pointer_base_y: f32 = -76;
pub const bank_pointer_half_width: f32 = 7;

pub const Fonts = struct {
    value: f32 = 56,
    label: f32 = 24,
    secondary: f32 = 28,
    mode: f32 = 30,
    time: f32 = 26,
    battery: f32 = 34,
    stick_label: f32 = 20,
};

// Colors (ImU32 is ABGR) ---------------------------------------------------------

pub const colors = struct {
    pub const panel_bg: u32 = 0x8C000000;
    pub const panel_border: u32 = 0x40FFFFFF;
    pub const value: u32 = 0xFFFFFFFF;
    pub const label: u32 = 0xFFC0C0C0;
    pub const unavailable: u32 = 0xFF8C8C8C;
    pub const accent: u32 = 0xFF40EAFF;
    pub const armed: u32 = 0xFF70DF70;
    pub const disarmed: u32 = 0xFFA0A0A0;
    pub const battery_ok: u32 = 0xFF70DF70;
    pub const battery_low: u32 = 0xFF33B3FF;
    pub const battery_critical: u32 = 0xFF4C4CFF;
    pub const sky: u32 = 0xD9B87932;
    pub const ground: u32 = 0xD9365F8B;
    pub const horizon_unavailable: u32 = 0xD9252525;
    pub const shadow: u32 = 0xA0000000;
    pub const stick_cross: u32 = 0xA0C0C0C0;
    pub const battery_bar_track: u32 = 0x40FFFFFF;
    /// Flown part of the GPS path (orange, like the GUI's flight path).
    pub const path_flown: u32 = 0xFF55B9FF;
    /// Part of the path still ahead.
    pub const path_ahead: u32 = 0x70FFFFFF;
    pub const dot_outline: u32 = 0xFF000000;
};

pub const dash = "\u{2014}";

// Layout -------------------------------------------------------------------------

pub const Layout = struct {
    unit: f32,
    margin: f32,
    /// The pill's maximum box; the drawn width depends on the text.
    mode: Rect,
    log_time_center_x: f32,
    log_time_y: f32,
    battery: Rect,
    minimap: Rect,
    speeds: Rect,
    altitude: Rect,
    horizon: Rect,
    heading_center_x: f32,
    heading_y: f32,
    stick_left: Rect,
    stick_right: Rect,
    stick_label_y: f32,
    font: Fonts,

    /// Reference value scaled to this output.
    pub fn s(l: Layout, v: f32) f32 {
        return v * l.unit;
    }

    /// Boxes reserved for every element, for the overlap and bounds checks.
    pub fn boxes(l: Layout) [10]Rect {
        const u = l.unit;
        return .{
            l.mode,
            l.minimap,
            .{ .x = l.log_time_center_x - log_time_box_width * u / 2, .y = l.log_time_y, .w = log_time_box_width * u, .h = l.font.time * 1.25 },
            l.battery,
            l.speeds,
            l.altitude,
            l.horizon,
            .{ .x = l.heading_center_x - heading_box_width * u / 2, .y = l.heading_y, .w = heading_box_width * u, .h = l.font.secondary * 1.2 },
            .{ .x = l.stick_left.x, .y = l.stick_label_y, .w = l.stick_left.w, .h = l.stick_left.bottom() - l.stick_label_y },
            .{ .x = l.stick_right.x, .y = l.stick_label_y, .w = l.stick_right.w, .h = l.stick_right.bottom() - l.stick_label_y },
        };
    }
};

pub fn unitFor(w: f32, h: f32) f32 {
    return @min(h / ref_height, w / ref_width);
}

pub fn compute(output: Rect) Layout {
    const u = unitFor(output.w, output.h);
    const m = margin * u;
    const x0 = output.x;
    const y0 = output.y;
    const W = output.w;
    const H = output.h;
    const panel_y = y0 + side_panel_center_y * H - side_panel_size.y * u / 2;
    const stick_y = y0 + H - m - stick_side * u;
    const defaults: Fonts = .{};
    var font: Fonts = undefined;
    inline for (@typeInfo(Fonts).@"struct".field_names) |name| @field(font, name) = @field(defaults, name) * u;
    return .{
        .unit = u,
        .margin = m,
        .mode = .{ .x = x0 + m, .y = y0 + m, .w = mode_max_width * u, .h = mode_height * u },
        .log_time_center_x = x0 + W / 2,
        .log_time_y = y0 + m + log_time_offset_y * u,
        .battery = .{ .x = x0 + W - m - battery_size.x * u, .y = y0 + m, .w = battery_size.x * u, .h = battery_size.y * u },
        .minimap = .{ .x = x0 + W - m - minimap_size.x * u, .y = y0 + m + (battery_size.y + minimap_gap) * u, .w = minimap_size.x * u, .h = minimap_size.y * u },
        .speeds = .{ .x = x0 + m, .y = panel_y, .w = side_panel_size.x * u, .h = side_panel_size.y * u },
        .altitude = .{ .x = x0 + W - m - side_panel_size.x * u, .y = panel_y, .w = side_panel_size.x * u, .h = side_panel_size.y * u },
        .horizon = .{ .x = x0 + (W - horizon_size.x * u) / 2, .y = y0 + H - m - (horizon_bottom_gap + horizon_size.y) * u, .w = horizon_size.x * u, .h = horizon_size.y * u },
        .heading_center_x = x0 + W / 2,
        .heading_y = y0 + H - m - heading_offset_from_bottom * u,
        .stick_left = .{ .x = x0 + m, .y = stick_y, .w = stick_side * u, .h = stick_side * u },
        .stick_right = .{ .x = x0 + m + (stick_side + stick_gap) * u, .y = stick_y, .w = stick_side * u, .h = stick_side * u },
        .stick_label_y = stick_y - stick_label_gap * u,
        .font = font,
    };
}

// Visibility and formatting --------------------------------------------------------

pub const Visibility = enum { hidden, placeholder, value };

pub fn visibility(comptime T: type, r: types.Result(T)) Visibility {
    return switch (r) {
        .available => .value,
        .unavailable => |reason| if (reason == .not_loaded) .hidden else .placeholder,
    };
}

fn print(buf: []u8, comptime format: []const u8, args: anytype) [:0]const u8 {
    return std.mem.printSentinel(buf, format, args, 0) catch dash;
}

pub fn formatSpeed(buf: []u8, r: types.Result(f32)) [:0]const u8 {
    return switch (r) {
        .available => |v| print(buf, "{d:.1}", .{v}),
        .unavailable => dash,
    };
}

pub const AltitudeText = struct { value: [:0]const u8, detail: [:0]const u8 };

/// Height relative to home/arming as the value with the AMSL altitude below
/// it; AMSL alone (labelled) when no relative reference exists. `buf` holds
/// both strings; at least 64 bytes.
pub fn formatAltitude(buf: []u8, r: types.Result(types.Altitude)) AltitudeText {
    const v = switch (r) {
        .available => |v| v,
        .unavailable => return .{ .value = dash, .detail = "" },
    };
    const half = buf.len / 2;
    if (v.relative_m) |rel| return .{
        .value = print(buf[0..half], "{d:.1}", .{rel}),
        .detail = print(buf[half..], "AMSL {d:.0}", .{v.amsl_m}),
    };
    return .{ .value = print(buf[0..half], "{d:.1}", .{v.amsl_m}), .detail = "AMSL" };
}

/// Yaw in radians to a compass heading rounded to whole degrees in [0, 360).
pub fn headingDegrees(yaw: f32) u16 {
    const degrees: i64 = @intFromFloat(@round(@as(f64, yaw) * 180.0 / std.math.pi));
    return @intCast(@mod(degrees, 360));
}

pub fn formatHeading(buf: []u8, r: types.Result(types.Attitude)) [:0]const u8 {
    return switch (r) {
        .available => |v| print(buf, "HDG {d:0>3}\u{00B0}", .{headingDegrees(v.yaw)}),
        .unavailable => "HDG " ++ dash,
    };
}

pub const BatteryLevel = enum { ok, low, critical, unknown };
pub const BatteryText = struct { percent: [:0]const u8, detail: [:0]const u8, level: BatteryLevel, fraction: ?f32 };

pub fn batteryLevel(remaining: f32) BatteryLevel {
    if (remaining >= 0.40) return .ok;
    if (remaining >= 0.20) return .low;
    return .critical;
}

/// `buf` holds both strings; at least 64 bytes.
pub fn formatBattery(buf: []u8, r: types.Result(types.Battery)) BatteryText {
    return switch (r) {
        .available => |v| blk: {
            const half = buf.len / 2;
            break :blk .{
                .percent = print(buf[0..half], "{d:.0} %", .{v.remaining * 100}),
                .detail = print(buf[half..], "{d:.1} V \u{00B7} {d:.1} A", .{ v.voltage_v, v.current_a }),
                .level = batteryLevel(v.remaining),
                .fraction = std.math.clamp(v.remaining, 0, 1),
            };
        },
        .unavailable => .{ .percent = dash ++ " %", .detail = dash, .level = .unknown, .fraction = null },
    };
}

pub const ModeText = struct {
    /// Mode name, then " · ARMED"/" · DISARMED" when the arming state is known.
    text: [:0]const u8,
    /// Length of the mode name within `text` (the rest is the arming suffix).
    name_len: usize,
    armed: ?bool,
};

pub fn formatMode(buf: []u8, r: types.Result(types.FlightMode)) ModeText {
    const v = switch (r) {
        .available => |v| v,
        .unavailable => return .{ .text = dash, .name_len = dash.len, .armed = null },
    };
    const name = types.flightModeName(v.nav_state);
    var name_buf: [32]u8 = undefined;
    const upper = if (std.mem.eql(u8, name, "Unknown/custom"))
        std.mem.print(&name_buf, "MODE {d}", .{v.nav_state}) catch unreachable
    else
        std.ascii.upperString(&name_buf, name);
    const armed: ?bool = switch (v.arming_state) {
        2 => true,
        1 => false,
        else => null,
    };
    const suffix = if (armed) |a| (if (a) " \u{00B7} ARMED" else " \u{00B7} DISARMED") else "";
    return .{ .text = print(buf, "{s}{s}", .{ upper, suffix }), .name_len = upper.len, .armed = armed };
}

/// `T+mm:ss.s`, `T+h:mm:ss.s` past an hour, `T−` (U+2212) when negative; empty for null.
pub fn formatLogTime(buf: []u8, seconds: ?f64) [:0]const u8 {
    const s = seconds orelse return "";
    const sign = if (s < 0) "\u{2212}" else "+";
    const tenths: u64 = @intFromFloat(@round(@abs(s) * 10));
    const t = tenths % 10;
    const total = tenths / 10;
    const h = total / 3600;
    const mm = (total / 60) % 60;
    const ss = total % 60;
    if (h > 0) return print(buf, "T{s}{d}:{d:0>2}:{d:0>2}.{d}", .{ sign, h, mm, ss, t });
    return print(buf, "T{s}{d:0>2}:{d:0>2}.{d}", .{ sign, mm, ss, t });
}

pub fn stickDot(box: Rect, x: f32, y: f32) Point {
    const r = stick_travel * box.w;
    return .{ .x = box.x + box.w / 2 + std.math.clamp(x, -1, 1) * r, .y = box.y + box.h / 2 - std.math.clamp(y, -1, 1) * r };
}

/// Center of the box plus `p` scaled from horizon.zig's 300x200 box.
pub fn horizonPoint(box: Rect, p: horizon.Point) Point {
    const k = box.w / horizon.width;
    return .{ .x = box.x + box.w / 2 + p.x * k, .y = box.y + box.h / 2 + p.y * k };
}

// GPS minimap -------------------------------------------------------------------------

/// The flight path projected once per export into the minimap box (north up,
/// aspect kept by path.project). Invalid samples become NaN points, which
/// break the line as in the GUI's flight path.
pub const PathView = struct {
    bounds: path.Bounds,
    points: []Point,
    timestamps: []u64,

    pub fn deinit(self: PathView, gpa: std.mem.Allocator) void {
        gpa.free(self.points);
        gpa.free(self.timestamps);
    }

    /// Null when no sample is valid (the panel is hidden).
    pub fn init(gpa: std.mem.Allocator, samples: []const types.Sample(types.Position), box: Rect, unit: f32) !?PathView {
        const b = path.bounds(samples) orelse return null;
        const points = try gpa.alloc(Point, samples.len);
        errdefer gpa.free(points);
        const timestamps = try gpa.alloc(u64, samples.len);
        for (samples, points, timestamps) |sample, *point, *t| {
            t.* = sample.timestamp_us;
            point.* = if (sample.valid) minimapPoint(box, b, sample.value, unit) else .{ .x = std.math.nan(f32), .y = std.math.nan(f32) };
        }
        return .{ .bounds = b, .points = points, .timestamps = timestamps };
    }

    /// Number of samples at or before `target_us` (the flown part); 0 for null.
    pub fn flownCount(self: PathView, target_us: ?u64) usize {
        const t = target_us orelse return 0;
        return std.sort.upperBound(u64, self.timestamps, t, struct {
            fn order(key: u64, item: u64) std.math.Order {
                return std.math.order(key, item);
            }
        }.order);
    }
};

pub fn minimapPoint(box: Rect, b: path.Bounds, position: types.Position, unit: f32) Point {
    const q = path.project(position, b, box.w, box.h, minimap_padding * unit);
    return .{ .x = box.x + q.x, .y = box.y + q.y };
}

// Tests ------------------------------------------------------------------------------

const testing = std.testing;

fn expectRect(expected: Rect, actual: Rect) !void {
    try testing.expectApproxEqAbs(expected.x, actual.x, 0.01);
    try testing.expectApproxEqAbs(expected.y, actual.y, 0.01);
    try testing.expectApproxEqAbs(expected.w, actual.w, 0.01);
    try testing.expectApproxEqAbs(expected.h, actual.h, 0.01);
}

fn scaled(r: Rect, f: f32) Rect {
    return .{ .x = r.x * f, .y = r.y * f, .w = r.w * f, .h = r.h * f };
}

test "1080p layout matches the reference geometry" {
    const l = compute(.{ .x = 0, .y = 0, .w = 1920, .h = 1080 });
    try testing.expectEqual(@as(f32, 1), l.unit);
    try testing.expectEqual(@as(f32, 36), l.margin);
    try expectRect(.{ .x = 36, .y = 36, .w = 560, .h = 52 }, l.mode);
    try testing.expectEqual(@as(f32, 960), l.log_time_center_x);
    try testing.expectEqual(@as(f32, 48), l.log_time_y);
    try expectRect(.{ .x = 1554, .y = 36, .w = 330, .h = 104 }, l.battery);
    try expectRect(.{ .x = 1554, .y = 154, .w = 330, .h = 200 }, l.minimap);
    try testing.expect(l.minimap.bottom() < l.altitude.y);
    try expectRect(.{ .x = 36, .y = 368.6, .w = 250, .h = 170 }, l.speeds);
    try expectRect(.{ .x = 1634, .y = 368.6, .w = 250, .h = 170 }, l.altitude);
    try expectRect(.{ .x = 780, .y = 764, .w = 360, .h = 240 }, l.horizon);
    try testing.expectEqual(@as(f32, 1010), l.heading_y);
    try expectRect(.{ .x = 36, .y = 868, .w = 176, .h = 176 }, l.stick_left);
    try expectRect(.{ .x = 236, .y = 868, .w = 176, .h = 176 }, l.stick_right);
    try testing.expectEqual(@as(f32, 56), l.font.value);
    try testing.expectEqual(@as(f32, 30), l.font.mode);
}

test "720p and 4K layouts are 2/3 and 2x of 1080p" {
    const ref = compute(.{ .x = 0, .y = 0, .w = 1920, .h = 1080 });
    for ([_]struct { w: f32, h: f32, f: f32 }{ .{ .w = 1280, .h = 720, .f = 2.0 / 3.0 }, .{ .w = 3840, .h = 2160, .f = 2 } }) |case| {
        const l = compute(.{ .x = 0, .y = 0, .w = case.w, .h = case.h });
        try testing.expectApproxEqAbs(case.f, l.unit, 1e-6);
        const a = ref.boxes();
        const b = l.boxes();
        for (a, b) |ra, rb| try expectRect(scaled(ra, case.f), rb);
        try testing.expectApproxEqAbs(ref.font.value * case.f, l.font.value, 1e-4);
    }
}

test "elements stay inside the output and never overlap" {
    for ([_][2]f32{ .{ 1920, 1080 }, .{ 1280, 720 }, .{ 3840, 2160 }, .{ 1440, 1080 }, .{ 1080, 1920 } }) |size| {
        const out: Rect = .{ .x = 0, .y = 0, .w = size[0], .h = size[1] };
        const boxes = compute(out).boxes();
        for (boxes, 0..) |a, i| {
            try testing.expect(a.inside(out));
            for (boxes[i + 1 ..]) |b| try testing.expect(!a.overlaps(b));
        }
    }
}

test "values format as specified" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("18.4", formatSpeed(&buf, .{ .available = 18.44 }));
    try testing.expectEqualStrings(dash, formatSpeed(&buf, .{ .unavailable = .stale_sample }));
    const amsl = formatAltitude(&buf, .{ .available = .{ .amsl_m = -3.5 } });
    try testing.expectEqualStrings("-3.5", amsl.value);
    try testing.expectEqualStrings("AMSL", amsl.detail);
    const rel = formatAltitude(&buf, .{ .available = .{ .amsl_m = 96.4, .relative_m = 12.34 } });
    try testing.expectEqualStrings("12.3", rel.value);
    try testing.expectEqualStrings("AMSL 96", rel.detail);
    try testing.expectEqualStrings(dash, formatAltitude(&buf, .{ .unavailable = .stale_sample }).value);
    try testing.expectEqualStrings("HDG 359\u{00B0}", formatHeading(&buf, .{ .available = .{ .roll = 0, .pitch = 0, .yaw = -0.0175 } }));
    try testing.expectEqualStrings("HDG 000\u{00B0}", formatHeading(&buf, .{ .available = .{ .roll = 0, .pitch = 0, .yaw = 6.2832 } }));
    try testing.expectEqualStrings("HDG 087\u{00B0}", formatHeading(&buf, .{ .available = .{ .roll = 0, .pitch = 0, .yaw = 87 * std.math.pi / 180.0 } }));
    try testing.expectEqualStrings("HDG " ++ dash, formatHeading(&buf, .{ .unavailable = .outside_range }));
    try testing.expectEqual(@as(u16, 0), headingDegrees(359.6 * std.math.pi / 180.0));

    const mode23 = formatMode(&buf, .{ .available = .{ .nav_state = 23, .arming_state = 0 } });
    try testing.expectEqualStrings("MODE 23", mode23.text);
    try testing.expect(mode23.armed == null);
    const pos = formatMode(&buf, .{ .available = .{ .nav_state = 2, .arming_state = 2 } });
    try testing.expectEqualStrings("POSITION \u{00B7} ARMED", pos.text);
    try testing.expectEqual(@as(usize, 8), pos.name_len);
    try testing.expectEqual(@as(?bool, true), pos.armed);
    try testing.expectEqualStrings("POSITION SLOW \u{00B7} DISARMED", formatMode(&buf, .{ .available = .{ .nav_state = 6, .arming_state = 1 } }).text);
    try testing.expectEqualStrings(dash, formatMode(&buf, .{ .unavailable = .invalid_sample }).text);

    try testing.expectEqualStrings("T\u{2212}00:03.2", formatLogTime(&buf, -3.2));
    try testing.expectEqualStrings("T+1:02:05.0", formatLogTime(&buf, 3725.04));
    try testing.expectEqualStrings("T+02:13.4", formatLogTime(&buf, 133.4));
    try testing.expectEqualStrings("", formatLogTime(&buf, null));

    const full = formatBattery(&buf, .{ .available = .{ .voltage_v = 15.8, .current_a = 12.3, .remaining = 0.76 } });
    try testing.expectEqualStrings("76 %", full.percent);
    try testing.expectEqualStrings("15.8 V \u{00B7} 12.3 A", full.detail);
    try testing.expectEqual(BatteryLevel.ok, full.level);
    try testing.expectEqual(BatteryLevel.critical, formatBattery(&buf, .{ .available = .{ .voltage_v = 0, .current_a = 0, .remaining = 0.19 } }).level);
    try testing.expectEqual(BatteryLevel.low, formatBattery(&buf, .{ .available = .{ .voltage_v = 0, .current_a = 0, .remaining = 0.39 } }).level);
    const none = formatBattery(&buf, .{ .unavailable = .stale_sample });
    try testing.expectEqualStrings(dash ++ " %", none.percent);
    try testing.expect(none.fraction == null);
}

test "visibility follows the unavailability reason" {
    try testing.expectEqual(Visibility.hidden, visibility(f32, .{ .unavailable = .not_loaded }));
    for ([_]types.Reason{ .no_video_position, .outside_range, .invalid_sample, .stale_sample }) |reason| {
        try testing.expectEqual(Visibility.placeholder, visibility(f32, .{ .unavailable = reason }));
    }
    try testing.expectEqual(Visibility.value, visibility(f32, .{ .available = 1 }));
}

test "stick dot is centered, moves up for positive y and clamps" {
    const box: Rect = .{ .x = 100, .y = 200, .w = 176, .h = 176 };
    const center = stickDot(box, 0, 0);
    try testing.expectEqual(Point{ .x = 188, .y = 288 }, center);
    const corner = stickDot(box, 1, 1);
    try testing.expect(corner.x > center.x and corner.y < center.y);
    try testing.expectEqual(corner, stickDot(box, 5, 3));
    try testing.expectApproxEqAbs(@as(f32, 188 + 0.44 * 176), corner.x, 1e-4);
}

test "horizon origin maps to the box center" {
    const box: Rect = .{ .x = 780, .y = 764, .w = 360, .h = 240 };
    const p = horizonPoint(box, horizon.transform(.{ .x = 0, .y = 0 }, 0, 0));
    try testing.expectEqual(Point{ .x = 960, .y = 884 }, p);
    const edge = horizonPoint(box, .{ .x = horizon.width / 2, .y = horizon.height / 2 });
    try testing.expectEqual(Point{ .x = 1140, .y = 1004 }, edge);
}

test "minimap path keeps north up, aspect and breaks at invalid samples" {
    const box: Rect = .{ .x = 1554, .y = 154, .w = 330, .h = 200 };
    const S = types.Sample(types.Position);
    const samples = [_]S{
        .{ .timestamp_us = 10, .value = .{ .latitude_deg = 45.0, .longitude_deg = 20.0 }, .valid = true },
        .{ .timestamp_us = 20, .value = .{ .latitude_deg = 0, .longitude_deg = 0 }, .valid = false },
        .{ .timestamp_us = 30, .value = .{ .latitude_deg = 45.001, .longitude_deg = 20.001 }, .valid = true },
        .{ .timestamp_us = 40, .value = .{ .latitude_deg = 45.0005, .longitude_deg = 20.0005 }, .valid = true },
    };
    const view = (try PathView.init(testing.allocator, &samples, box, 1)).?;
    defer view.deinit(testing.allocator);
    try testing.expect(std.math.isNan(view.points[1].x));
    for ([_]usize{ 0, 2, 3 }) |i| {
        const p = view.points[i];
        try testing.expect(p.x >= box.x + minimap_padding - 0.01 and p.x <= box.right() - minimap_padding + 0.01);
        try testing.expect(p.y >= box.y + minimap_padding - 0.01 and p.y <= box.bottom() - minimap_padding + 0.01);
    }
    // North is up: the later, more northern sample is higher; a square span stays square.
    try testing.expect(view.points[2].y < view.points[0].y);
    try testing.expectApproxEqAbs(view.points[2].x - view.points[0].x, view.points[0].y - view.points[2].y, 0.01);
    try testing.expectApproxEqAbs(box.x + box.w / 2, view.points[3].x, 0.01);
    try testing.expectEqual(@as(usize, 0), view.flownCount(null));
    try testing.expectEqual(@as(usize, 0), view.flownCount(5));
    try testing.expectEqual(@as(usize, 3), view.flownCount(30));
    try testing.expectEqual(@as(usize, 4), view.flownCount(99));

    const none = [_]S{.{ .timestamp_us = 1, .value = .{ .latitude_deg = 1, .longitude_deg = 1 }, .valid = false }};
    try testing.expect((try PathView.init(testing.allocator, &none, box, 1)) == null);
}
