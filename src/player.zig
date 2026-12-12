const std = @import("std");
const c = @import("c.zig").bindings;
const playback = @import("playback.zig");
const Player = @This();

handle: *c.mpv_handle,
renderer: *c.mpv_render_context,
loaded: bool = false,
loading: bool = false,
paused: bool = true,
speed: f64 = 1,
seekable: bool = false,
seeking: bool = false,
eof: bool = false,
position: ?f64 = null,
duration: ?f64 = null,
rendered_frames: usize = 0,
/// Counts MPV_EVENT_PLAYBACK_RESTART: after a load or seek, the first frame
/// has been shown and time-pos holds its PTS.
playback_restarts: u64 = 0,
video_ready: bool = false,
error_buffer: [512:0]u8 = @splat(0),

fn getProc(_: ?*anyopaque, name: [*c]const u8) callconv(.c) ?*anyopaque {
    return @ptrCast(@constCast(c.glfwGetProcAddress(name)));
}

fn wake(_: ?*anyopaque) callconv(.c) void {
    c.glfwPostEmptyEvent();
}

/// `review` drives the interactive GUI. `encode` adds options for frame-exact,
/// untimed stepping without audio output (video export).
pub const Mode = enum { review, encode };

pub fn init(mode: Mode) !Player {
    const handle = c.mpv_create() orelse return error.MpvCreationFailed;
    errdefer c.mpv_terminate_destroy(handle);
    for ([_][2][*:0]const u8{
        .{ "vo", "libmpv" },                 .{ "config", "no" },
        .{ "input-default-bindings", "no" }, .{ "input-vo-keyboard", "no" },
        .{ "osc", "no" },                    .{ "osd-level", "0" },
        .{ "keep-open", "yes" },             .{ "pause", "yes" },
    }) |option| {
        if (c.mpv_set_option_string(handle, option[0], option[1]) < 0) return error.MpvOptionFailed;
    }
    // Encode extras beyond the export spec: load-scripts=no keeps user and
    // builtin Lua scripts out of the pipeline. gpu-dumb-mode=yes disables
    // the cached-output path: a paused (still) frame is otherwise drawn into
    // a cache texture and blitted into the target FBO, and under Mesa that
    // blit intermittently left the export FBO black for a whole run (7 of 8
    // runs black with internal_format 0, about half with GL_RGBA8; 18 of 18
    // correct with dumb mode). The export renders 1:1 without scaling, so
    // dumb mode loses nothing that matters here: colors match the source
    // within 1/255, and it is about 2.5x faster under llvmpipe.
    if (mode == .encode) for ([_][2][*:0]const u8{
        .{ "audio", "no" },              .{ "untimed", "yes" },
        .{ "framedrop", "no" },          .{ "hr-seek", "yes" },
        .{ "hr-seek-framedrop", "no" },  .{ "hwdec", "no" },
        .{ "sid", "no" },                .{ "sub-auto", "no" },
        .{ "video-timing-offset", "0" }, .{ "load-scripts", "no" },
        .{ "gpu-dumb-mode", "yes" },
    }) |option| {
        if (c.mpv_set_option_string(handle, option[0], option[1]) < 0) return error.MpvOptionFailed;
    };
    if (c.mpv_initialize(handle) < 0) return error.MpvInitializationFailed;
    var gl_params: c.mpv_opengl_init_params = .{ .get_proc_address = getProc, .get_proc_address_ctx = null };
    var params = [_]c.mpv_render_param{
        .{ .type = c.MPV_RENDER_PARAM_API_TYPE, .data = @ptrCast(@constCast(c.MPV_RENDER_API_TYPE_OPENGL)) },
        .{ .type = c.MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, .data = &gl_params },
        .{ .type = c.MPV_RENDER_PARAM_INVALID, .data = null },
    };
    var renderer: ?*c.mpv_render_context = null;
    if (c.mpv_render_context_create(&renderer, handle, &params) < 0) return error.MpvRenderInitializationFailed;
    errdefer c.mpv_render_context_free(renderer.?);
    for ([_][*:0]const u8{ "time-pos", "duration", "pause", "seekable", "seeking", "eof-reached" }, 1..) |name, id| {
        const format: c.mpv_format = if (id <= 2) c.MPV_FORMAT_DOUBLE else c.MPV_FORMAT_FLAG;
        if (c.mpv_observe_property(handle, id, name, format) < 0) return error.MpvObserveFailed;
    }
    if (c.mpv_observe_property(handle, 7, "video-out-params/w", c.MPV_FORMAT_INT64) < 0) return error.MpvObserveFailed;
    if (c.mpv_observe_property(handle, 8, "speed", c.MPV_FORMAT_DOUBLE) < 0) return error.MpvObserveFailed;
    c.mpv_set_wakeup_callback(handle, wake, null);
    c.mpv_render_context_set_update_callback(renderer.?, wake, null);
    return .{ .handle = handle, .renderer = renderer.? };
}

pub fn deinit(self: *Player) void {
    c.mpv_set_wakeup_callback(self.handle, null, null);
    c.mpv_render_context_set_update_callback(self.renderer, null, null);
    c.mpv_render_context_free(self.renderer);
    c.mpv_terminate_destroy(self.handle);
}

fn check(self: *Player, result: c_int) bool {
    if (result >= 0) return true;
    _ = std.mem.printSentinel(&self.error_buffer, "mpv: {s}", .{c.mpv_error_string(result)}, 0) catch unreachable;
    std.log.err("{s}", .{self.errorMessage()});
    return false;
}

pub fn errorMessage(self: *const Player) [:0]const u8 {
    return std.mem.sliceTo(&self.error_buffer, 0);
}

pub fn load(self: *Player, path: [:0]const u8) void {
    if (path.len == 0) return;
    // Consume notifications from the previous file before clearing its state.
    self.pollEvents();
    self.error_buffer[0] = 0;
    self.loaded = false;
    self.loading = true;
    self.position = null;
    self.duration = null;
    self.seekable = false;
    self.eof = false;
    self.video_ready = false;
    self.rendered_frames = 0;
    self.setPaused(true);
    var args = [_][*c]const u8{ "loadfile", path.ptr, "replace", null };
    if (!self.check(c.mpv_command_async(self.handle, 1, &args))) self.loading = false;
}

pub fn setPaused(self: *Player, paused: bool) void {
    var flag: c_int = @intFromBool(paused);
    if (self.check(c.mpv_set_property_async(self.handle, 0, "pause", c.MPV_FORMAT_FLAG, &flag))) self.paused = paused;
}

pub fn togglePause(self: *Player) void {
    if (!self.loaded) return;
    if (self.eof) {
        self.seekAbsolute(0);
        self.setPaused(false);
    } else self.setPaused(!self.paused);
}

pub fn setSpeed(self: *Player, speed: f64) void {
    var value = playback.clampSpeed(speed);
    if (self.check(c.mpv_set_property_async(self.handle, 0, "speed", c.MPV_FORMAT_DOUBLE, &value))) self.speed = value;
}

pub fn decreaseSpeed(self: *Player) void {
    self.setSpeed(playback.stepSpeed(self.speed, false));
}

pub fn increaseSpeed(self: *Player) void {
    self.setSpeed(playback.stepSpeed(self.speed, true));
}

pub fn seekAbsolute(self: *Player, seconds: f64) void {
    if (!self.loaded or !self.seekable) return;
    var buffer: [64]u8 = undefined;
    const value = std.mem.printSentinel(&buffer, "{d:.6}", .{playback.clampSeek(seconds, self.duration)}, 0) catch unreachable;
    var args = [_][*c]const u8{ "seek", value, "absolute+exact", null };
    _ = self.check(c.mpv_command_async(self.handle, 0, &args));
}

pub fn seekRelative(self: *Player, seconds: f64) void {
    self.seekAbsolute((self.position orelse return) + seconds);
}

pub fn pollEvents(self: *Player) void {
    while (true) {
        const event = c.mpv_wait_event(self.handle, 0).*;
        switch (event.event_id) {
            c.MPV_EVENT_NONE => break,
            c.MPV_EVENT_PLAYBACK_RESTART => self.playback_restarts += 1,
            c.MPV_EVENT_FILE_LOADED => {
                self.loaded = true;
                self.loading = false;
            },
            c.MPV_EVENT_END_FILE => {
                const end: *const c.mpv_event_end_file = @ptrCast(@alignCast(event.data));
                if (end.reason == c.MPV_END_FILE_REASON_ERROR) {
                    self.loading = false;
                    self.loaded = false;
                    _ = self.check(end.@"error");
                }
            },
            c.MPV_EVENT_COMMAND_REPLY, c.MPV_EVENT_SET_PROPERTY_REPLY => {
                if (!self.check(event.@"error") and event.reply_userdata == 1) self.loading = false;
            },
            c.MPV_EVENT_PROPERTY_CHANGE => {
                const prop: *const c.mpv_event_property = @ptrCast(@alignCast(event.data));
                if (event.reply_userdata == 8) {
                    if (prop.format == c.MPV_FORMAT_DOUBLE) {
                        const speed = @as(*const f64, @ptrCast(@alignCast(prop.data))).*;
                        if (std.math.isFinite(speed) and speed > 0) self.speed = speed;
                    }
                } else if (event.reply_userdata == 7) {
                    self.video_ready = prop.format == c.MPV_FORMAT_INT64 and @as(*const i64, @ptrCast(@alignCast(prop.data))).* > 0;
                } else if (event.reply_userdata <= 2) {
                    const value: ?f64 = if (prop.format == c.MPV_FORMAT_DOUBLE) @as(*const f64, @ptrCast(@alignCast(prop.data))).* else null;
                    if (event.reply_userdata == 1) self.position = value else self.duration = value;
                } else {
                    const flag = prop.format == c.MPV_FORMAT_FLAG and @as(*const c_int, @ptrCast(@alignCast(prop.data))).* != 0;
                    switch (event.reply_userdata) {
                        3 => self.paused = flag,
                        4 => self.seekable = flag,
                        5 => self.seeking = flag,
                        6 => self.eof = flag,
                        else => {},
                    }
                }
            },
            else => {},
        }
    }
}

pub const Target = struct {
    /// 0 is the default framebuffer (GUI).
    fbo: c_uint,
    width: c_int,
    height: c_int,
    /// GUI: true (mpv may wait for the frame's display time). Encode: false.
    block_for_target_time: bool = true,
    /// GUI: true, render() polls mpv_render_context_update itself. Encode:
    /// false, the caller already did through nextFrame(); a second poll could
    /// consume the update flag of a frame queued in between, and that frame
    /// would be drawn while nextFrame() had reported a redraw.
    poll_update: bool = true,
};

pub fn render(self: *Player, target: Target) void {
    if (target.poll_update) _ = c.mpv_render_context_update(self.renderer);
    if (!self.loaded) return;
    // 0x8058 = GL_RGBA8, the format of the export's renderbuffer; 0 lets mpv
    // guess (default framebuffer).
    var fbo: c.mpv_opengl_fbo = .{ .fbo = @intCast(target.fbo), .w = target.width, .h = target.height, .internal_format = if (target.fbo == 0) 0 else 0x8058 };
    var flip: c_int = 1;
    var block: c_int = @intFromBool(target.block_for_target_time);
    var params = [_]c.mpv_render_param{
        .{ .type = c.MPV_RENDER_PARAM_OPENGL_FBO, .data = &fbo },
        .{ .type = c.MPV_RENDER_PARAM_FLIP_Y, .data = &flip },
        .{ .type = c.MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, .data = &block },
        .{ .type = c.MPV_RENDER_PARAM_INVALID, .data = null },
    };
    if (self.check(c.mpv_render_context_render(self.renderer, &params)) and self.video_ready) self.rendered_frames += 1;
}

pub const NextFrame = struct {
    /// mpv_render_context_update returned MPV_RENDER_UPDATE_FRAME: render() must be called.
    update: bool,
    /// The pending frame is a new video frame (PRESENT, neither REDRAW nor REPEAT).
    new_frame: bool,
};

/// Polls the render context for a pending frame. Call on the GL thread before render().
pub fn nextFrame(self: *Player) NextFrame {
    const flags = c.mpv_render_context_update(self.renderer);
    const update = flags & c.MPV_RENDER_UPDATE_FRAME != 0;
    var info: c.mpv_render_frame_info = .{ .flags = 0, .target_time = 0 };
    var new_frame = false;
    if (update and c.mpv_render_context_get_info(self.renderer, .{ .type = c.MPV_RENDER_PARAM_NEXT_FRAME_INFO, .data = &info }) >= 0) {
        const present = info.flags & c.MPV_RENDER_FRAME_INFO_PRESENT != 0;
        const old = info.flags & (c.MPV_RENDER_FRAME_INFO_REDRAW | c.MPV_RENDER_FRAME_INFO_REPEAT) != 0;
        new_frame = present and !old;
    }
    return .{ .update = update, .new_frame = new_frame };
}

/// Plays exactly one frame and pauses again ("frame-step", asynchronous).
pub fn frameStep(self: *Player) bool {
    var args = [_][*c]const u8{ "frame-step", null };
    return self.check(c.mpv_command_async(self.handle, 0, &args));
}

/// Synchronous property read; null when mpv has no value.
pub fn getDouble(self: *Player, name: [*:0]const u8) ?f64 {
    var value: f64 = 0;
    if (c.mpv_get_property(self.handle, name, c.MPV_FORMAT_DOUBLE, &value) < 0) return null;
    return value;
}

pub fn getInt(self: *Player, name: [*:0]const u8) ?i64 {
    var value: i64 = 0;
    if (c.mpv_get_property(self.handle, name, c.MPV_FORMAT_INT64, &value) < 0) return null;
    return value;
}
