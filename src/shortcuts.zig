const std = @import("std");
const c = @import("c.zig").bindings;
const Player = @import("player.zig");
const Shortcuts = @This();
const Ui = @import("ui.zig");

const HandlerFn = *const fn (*anyopaque) void;
const Handler = struct {
    fun: HandlerFn,
    target: BindingTarget,
};
const Binding = struct {
    key: c_int,
    modifiers: c_int = 0,
    repeat: bool = false,
    handler: Handler,
    /// Line shown by the in-app shortcut help. Bindings covered by another
    /// line (the shifted variant of the same key) stay empty and hidden.
    help: [:0]const u8 = "",
};
const BindingTarget = enum { PLAYER, UI, SEEK };
/// Seek handlers receive both the player and the UI: with a loaded video they
/// seek the video, otherwise they move the video-less telemetry review cursor.
const SeekContext = struct {
    player: *Player,
    ui: *Ui,
};

// Add keyboard shortcuts here. Modifiers must match exactly (lock keys ignored).
// - and +/= (Shift) scale the whole UI; 0 resets it. Playback speed moved to
// [ and ] to free the plus/minus keys for scaling. Shift+/ (?) toggles help.
const bindings = [_]Binding{
    .{ .key = c.GLFW_KEY_SPACE, .handler = .{ .target = .PLAYER, .fun = @ptrCast(&Player.togglePause) }, .help = "Space: toggle play/pause" },
    .{ .key = c.GLFW_KEY_LEFT, .repeat = true, .handler = .{ .target = .SEEK, .fun = @ptrCast(&seekBackward) }, .help = "Left: seek 5 s back (Shift: 30 s, Alt: 0.5 s)" },
    .{ .key = c.GLFW_KEY_RIGHT, .repeat = true, .handler = .{ .target = .SEEK, .fun = @ptrCast(&seekForward) }, .help = "Right: seek 5 s forward (Shift: 30 s, Alt: 0.5 s)" },
    .{ .key = c.GLFW_KEY_LEFT, .modifiers = c.GLFW_MOD_SHIFT, .repeat = true, .handler = .{ .target = .SEEK, .fun = @ptrCast(&seekBackwardFast) } },
    .{ .key = c.GLFW_KEY_RIGHT, .modifiers = c.GLFW_MOD_SHIFT, .repeat = true, .handler = .{ .target = .SEEK, .fun = @ptrCast(&seekForwardFast) } },
    .{ .key = c.GLFW_KEY_LEFT, .modifiers = c.GLFW_MOD_ALT, .repeat = true, .handler = .{ .target = .SEEK, .fun = @ptrCast(&seekBackwardFine) } },
    .{ .key = c.GLFW_KEY_RIGHT, .modifiers = c.GLFW_MOD_ALT, .repeat = true, .handler = .{ .target = .SEEK, .fun = @ptrCast(&seekForwardFine) } },
    .{ .key = c.GLFW_KEY_HOME, .handler = .{ .target = .SEEK, .fun = @ptrCast(&seekStart) }, .help = "Home: seek to the start" },
    .{ .key = c.GLFW_KEY_S, .modifiers = c.GLFW_MOD_CONTROL, .handler = .{ .target = .UI, .fun = @ptrCast(&Ui.requestSaveSyncName) }, .help = "Ctrl+S: rename the video to encode the ULog and offset" },
    .{ .key = c.GLFW_KEY_MINUS, .repeat = true, .handler = .{ .target = .UI, .fun = @ptrCast(&Ui.scaleDown) }, .help = "- and + / =: shrink and grow the whole UI" },
    .{ .key = c.GLFW_KEY_EQUAL, .repeat = true, .handler = .{ .target = .UI, .fun = @ptrCast(&Ui.scaleUp) } },
    .{ .key = c.GLFW_KEY_EQUAL, .modifiers = c.GLFW_MOD_SHIFT, .repeat = true, .handler = .{ .target = .UI, .fun = @ptrCast(&Ui.scaleUp) } },
    .{ .key = c.GLFW_KEY_0, .handler = .{ .target = .UI, .fun = @ptrCast(&Ui.resetScale) }, .help = "0: reset the UI scale" },
    .{ .key = c.GLFW_KEY_LEFT_BRACKET, .repeat = true, .handler = .{ .target = .PLAYER, .fun = @ptrCast(&Player.decreaseSpeed) }, .help = "[ and ]: decrease and increase playback speed" },
    .{ .key = c.GLFW_KEY_RIGHT_BRACKET, .repeat = true, .handler = .{ .target = .PLAYER, .fun = @ptrCast(&Player.increaseSpeed) } },
    .{ .key = c.GLFW_KEY_G, .handler = .{ .target = .UI, .fun = @ptrCast(&Ui.toggleGraphs) }, .help = "G: show or hide the telemetry graphs panel" },
    .{ .key = c.GLFW_KEY_F, .handler = .{ .target = .UI, .fun = @ptrCast(&Ui.toggleGraphsFullscreen) }, .help = "F: toggle the telemetry graphs panel fullscreen" },
    .{ .key = c.GLFW_KEY_SLASH, .modifiers = c.GLFW_MOD_SHIFT, .handler = .{ .target = .UI, .fun = @ptrCast(&Ui.toggleHelp) }, .help = "?: show or hide this shortcut help" },
};

/// Shortcut help lines in binding order, derived from the binding table so
/// the list cannot drift from the actual bindings.
pub const help_lines = blk: {
    var lines: []const [:0]const u8 = &.{};
    for (bindings) |binding| {
        if (binding.help.len > 0) lines = lines ++ &[_][:0]const u8{binding.help};
    }
    break :blk lines;
};

pending: [64]Handler = undefined,
pending_count: usize = 0,

/// Install before ImGui's GLFW backend so it chains this callback and still
/// receives every key event. The window user pointer is owned by Shortcuts.
pub fn install(self: *Shortcuts, window: *c.GLFWwindow) void {
    c.glfwSetWindowUserPointer(window, self);
    _ = c.glfwSetKeyCallback(window, keyCallback);
}

/// Call after the ImGui backend shuts down, while the window is still alive.
pub fn uninstall(_: *Shortcuts, window: *c.GLFWwindow) void {
    _ = c.glfwSetKeyCallback(window, null);
    c.glfwSetWindowUserPointer(window, null);
}

fn match(key: c_int, action: c_int, modifiers: c_int) ?Handler {
    const relevant_modifiers = modifiers & (c.GLFW_MOD_SHIFT | c.GLFW_MOD_CONTROL | c.GLFW_MOD_ALT | c.GLFW_MOD_SUPER);
    for (bindings) |binding| {
        if (binding.key == key and binding.modifiers == relevant_modifiers and
            (action == c.GLFW_PRESS or (action == c.GLFW_REPEAT and binding.repeat)))
            return binding.handler;
    }
    return null;
}

fn keyCallback(window: ?*c.GLFWwindow, key: c_int, _: c_int, action: c_int, modifiers: c_int) callconv(.c) void {
    const self: *Shortcuts = @ptrCast(@alignCast(c.glfwGetWindowUserPointer(window) orelse return));
    const handler = match(key, action, modifiers) orelse return;
    // Defer playback actions until mpv notifications and this frame's UI have
    // been processed. A full queue drops excess events rather than allocating.
    if (self.pending_count == self.pending.len) return;
    self.pending[self.pending_count] = handler;
    self.pending_count += 1;
}

pub fn dispatch(self: *Shortcuts, player: *Player, ui: *Ui, text_input: bool) void {
    defer self.pending_count = 0;
    // Shortcuts stay active even while an ImGui window has keyboard focus;
    // only an active text input field suppresses them, so typing into a
    // field never triggers a bound action.
    if (text_input) return;
    var seek_context = SeekContext{ .player = player, .ui = ui };
    for (self.pending[0..self.pending_count]) |handler| {
        handler.fun(switch (handler.target) {
            .PLAYER => player,
            .UI => ui,
            .SEEK => &seek_context,
        });
    }
}

fn seekBackward(context: *SeekContext) void {
    if (context.player.loaded) context.player.seekRelative(-5) else context.ui.nudgeReview(-5);
}

fn seekForward(context: *SeekContext) void {
    if (context.player.loaded) context.player.seekRelative(5) else context.ui.nudgeReview(5);
}

fn seekBackwardFast(context: *SeekContext) void {
    if (context.player.loaded) context.player.seekRelative(-30) else context.ui.nudgeReview(-30);
}

fn seekForwardFast(context: *SeekContext) void {
    if (context.player.loaded) context.player.seekRelative(30) else context.ui.nudgeReview(30);
}

fn seekBackwardFine(context: *SeekContext) void {
    if (context.player.loaded) context.player.seekRelative(-0.5) else context.ui.nudgeReview(-0.5);
}

fn seekForwardFine(context: *SeekContext) void {
    if (context.player.loaded) context.player.seekRelative(0.5) else context.ui.nudgeReview(0.5);
}

fn seekStart(context: *SeekContext) void {
    if (context.player.loaded) context.player.seekAbsolute(0) else context.ui.seekReview(0);
}

fn expectHandler(actual: ?Handler, target: BindingTarget, expected: anytype) !void {
    const handler = actual orelse return error.TestExpectedHandler;
    try std.testing.expectEqual(target, handler.target);
    try std.testing.expect(handler.fun == @as(HandlerFn, @ptrCast(expected)));
}

test "shortcut matching respects actions and modifiers" {
    try expectHandler(match(c.GLFW_KEY_SPACE, c.GLFW_PRESS, 0), .PLAYER, &Player.togglePause);
    try std.testing.expect(match(c.GLFW_KEY_SPACE, c.GLFW_REPEAT, 0) == null);
    try std.testing.expect(match(c.GLFW_KEY_SPACE, c.GLFW_RELEASE, 0) == null);
    try expectHandler(match(c.GLFW_KEY_LEFT, c.GLFW_PRESS, 0), .SEEK, &seekBackward);
    try expectHandler(match(c.GLFW_KEY_RIGHT, c.GLFW_REPEAT, 0), .SEEK, &seekForward);
    try expectHandler(match(c.GLFW_KEY_LEFT, c.GLFW_REPEAT, c.GLFW_MOD_SHIFT), .SEEK, &seekBackwardFast);
    try expectHandler(match(c.GLFW_KEY_RIGHT, c.GLFW_PRESS, c.GLFW_MOD_SHIFT), .SEEK, &seekForwardFast);
    try expectHandler(match(c.GLFW_KEY_LEFT, c.GLFW_PRESS, c.GLFW_MOD_ALT), .SEEK, &seekBackwardFine);
    try expectHandler(match(c.GLFW_KEY_RIGHT, c.GLFW_REPEAT, c.GLFW_MOD_ALT), .SEEK, &seekForwardFine);
    try expectHandler(match(c.GLFW_KEY_HOME, c.GLFW_PRESS, 0), .SEEK, &seekStart);
    try expectHandler(match(c.GLFW_KEY_S, c.GLFW_PRESS, c.GLFW_MOD_CONTROL), .UI, &Ui.requestSaveSyncName);
    try std.testing.expect(match(c.GLFW_KEY_S, c.GLFW_PRESS, 0) == null);
    try std.testing.expect(match(c.GLFW_KEY_S, c.GLFW_REPEAT, c.GLFW_MOD_CONTROL) == null);
    try std.testing.expect(match(c.GLFW_KEY_LEFT, c.GLFW_PRESS, c.GLFW_MOD_CONTROL) == null);
    try std.testing.expect(match(c.GLFW_KEY_RIGHT, c.GLFW_PRESS, c.GLFW_MOD_SHIFT | c.GLFW_MOD_ALT) == null);
    try expectHandler(match(c.GLFW_KEY_SPACE, c.GLFW_PRESS, c.GLFW_MOD_CAPS_LOCK), .PLAYER, &Player.togglePause);
    try std.testing.expect(match(c.GLFW_KEY_A, c.GLFW_PRESS, 0) == null);
    try expectHandler(match(c.GLFW_KEY_MINUS, c.GLFW_PRESS, 0), .UI, &Ui.scaleDown);
    try expectHandler(match(c.GLFW_KEY_EQUAL, c.GLFW_PRESS, 0), .UI, &Ui.scaleUp);
    try expectHandler(match(c.GLFW_KEY_EQUAL, c.GLFW_PRESS, c.GLFW_MOD_SHIFT), .UI, &Ui.scaleUp);
    try expectHandler(match(c.GLFW_KEY_0, c.GLFW_PRESS, 0), .UI, &Ui.resetScale);
    try expectHandler(match(c.GLFW_KEY_LEFT_BRACKET, c.GLFW_PRESS, 0), .PLAYER, &Player.decreaseSpeed);
    try expectHandler(match(c.GLFW_KEY_RIGHT_BRACKET, c.GLFW_PRESS, 0), .PLAYER, &Player.increaseSpeed);
    try expectHandler(match(c.GLFW_KEY_G, c.GLFW_PRESS, 0), .UI, &Ui.toggleGraphs);
    try expectHandler(match(c.GLFW_KEY_F, c.GLFW_PRESS, 0), .UI, &Ui.toggleGraphsFullscreen);
    try std.testing.expect(match(c.GLFW_KEY_F, c.GLFW_REPEAT, 0) == null);
    try expectHandler(match(c.GLFW_KEY_SLASH, c.GLFW_PRESS, c.GLFW_MOD_SHIFT), .UI, &Ui.toggleHelp);
    try std.testing.expect(match(c.GLFW_KEY_SLASH, c.GLFW_PRESS, 0) == null);
    try std.testing.expect(match(c.GLFW_KEY_SLASH, c.GLFW_REPEAT, c.GLFW_MOD_SHIFT) == null);
    try std.testing.expect(match(c.GLFW_KEY_MINUS, c.GLFW_REPEAT, 0) != null);
    try std.testing.expect(match(c.GLFW_KEY_EQUAL, c.GLFW_REPEAT, 0) != null);
    try std.testing.expect(match(c.GLFW_KEY_EQUAL, c.GLFW_RELEASE, 0) == null);
    try std.testing.expect(match(c.GLFW_KEY_0, c.GLFW_REPEAT, 0) == null);
    try std.testing.expect(match(c.GLFW_KEY_MINUS, c.GLFW_PRESS, c.GLFW_MOD_CONTROL) == null);
    try std.testing.expect(match(c.GLFW_KEY_MINUS, c.GLFW_PRESS, c.GLFW_MOD_SHIFT) == null);
}

test "shortcut events are discarded only while typing in a text field" {
    const Actions = struct {
        fn pause(player: *Player) void {
            player.paused = true;
        }
    };
    var shortcuts: Shortcuts = .{};
    // Text input must not touch the player, which has no initialized mpv handle.
    var player: Player = undefined;
    var ui: Ui = undefined;
    shortcuts.pending[0] = .{ .target = .PLAYER, .fun = @ptrCast(&Actions.pause) };
    shortcuts.pending_count = 1;
    shortcuts.dispatch(&player, &ui, true);
    try std.testing.expectEqual(@as(usize, 0), shortcuts.pending_count);
    try std.testing.expect(!player.paused);
    // ImGui keyboard focus no longer discards shortcut events.
    shortcuts.pending_count = 1;
    shortcuts.dispatch(&player, &ui, false);
    try std.testing.expect(player.paused);
    try std.testing.expectEqual(@as(usize, 0), shortcuts.pending_count);
}

test "shortcut events dispatch once in order" {
    const Actions = struct {
        fn pause(player: *Player) void {
            player.paused = true;
        }
        fn toggle(player: *Player) void {
            player.paused = !player.paused;
        }
    };
    var shortcuts: Shortcuts = .{};
    var player: Player = undefined;
    var ui: Ui = undefined;
    shortcuts.pending[0] = .{ .target = .PLAYER, .fun = @ptrCast(&Actions.pause) };
    shortcuts.pending[1] = .{ .target = .PLAYER, .fun = @ptrCast(&Actions.toggle) };
    shortcuts.pending_count = 2;
    shortcuts.dispatch(&player, &ui, false);
    try std.testing.expect(!player.paused);
    try std.testing.expectEqual(@as(usize, 0), shortcuts.pending_count);
    shortcuts.dispatch(&player, &ui, false);
    try std.testing.expect(!player.paused);
}

test "help lines come from the bindings with help text" {
    var expected: usize = 0;
    for (bindings) |binding| {
        if (binding.help.len > 0) expected += 1;
    }
    try std.testing.expect(expected > 0);
    try std.testing.expectEqual(expected, help_lines.len);
    for (help_lines) |line| try std.testing.expect(line.len > 0);
}

test "scale shortcuts dispatch to the ui" {
    var shortcuts: Shortcuts = .{};
    var player: Player = .{ .handle = undefined, .renderer = undefined };
    var ui: Ui = .{};
    shortcuts.pending[0] = .{ .target = .UI, .fun = @ptrCast(&Ui.scaleUp) };
    shortcuts.pending[1] = .{ .target = .UI, .fun = @ptrCast(&Ui.scaleDown) };
    shortcuts.pending[2] = .{ .target = .UI, .fun = @ptrCast(&Ui.resetScale) };
    shortcuts.pending_count = 3;
    shortcuts.dispatch(&player, &ui, false);
    try std.testing.expectEqual(@as(f32, 1), ui.ui_scale);
    shortcuts.pending[0] = .{ .target = .UI, .fun = @ptrCast(&Ui.scaleUp) };
    shortcuts.pending_count = 1;
    shortcuts.dispatch(&player, &ui, false);
    try std.testing.expectEqual(@as(f32, 1.25), ui.ui_scale);
}

test "seek shortcuts move the review cursor without a loaded video" {
    var shortcuts: Shortcuts = .{};
    var player: Player = .{ .handle = undefined, .renderer = undefined };
    var ui: Ui = .{};
    ui.review_duration = 10;
    shortcuts.pending[0] = .{ .target = .SEEK, .fun = @ptrCast(&seekForwardFast) };
    shortcuts.pending_count = 1;
    shortcuts.dispatch(&player, &ui, false);
    try std.testing.expectEqual(@as(f64, 10), ui.review_position);
    shortcuts.pending[0] = .{ .target = .SEEK, .fun = @ptrCast(&seekStart) };
    shortcuts.pending_count = 1;
    shortcuts.dispatch(&player, &ui, false);
    try std.testing.expectEqual(@as(f64, 0), ui.review_position);
}

test "fullscreen graphs shortcut toggles and reveals the panel" {
    var shortcuts: Shortcuts = .{};
    var player: Player = .{ .handle = undefined, .renderer = undefined };
    var ui: Ui = .{};
    ui.show_graphs = false;
    shortcuts.pending[0] = .{ .target = .UI, .fun = @ptrCast(&Ui.toggleGraphsFullscreen) };
    shortcuts.pending_count = 1;
    shortcuts.dispatch(&player, &ui, false);
    try std.testing.expect(ui.graphs_fullscreen and ui.show_graphs);
    shortcuts.pending_count = 1;
    shortcuts.dispatch(&player, &ui, false);
    try std.testing.expect(!ui.graphs_fullscreen and ui.show_graphs);
    // Typing in a text field leaves the layout unchanged.
    shortcuts.pending_count = 1;
    shortcuts.dispatch(&player, &ui, true);
    try std.testing.expect(!ui.graphs_fullscreen);
}
