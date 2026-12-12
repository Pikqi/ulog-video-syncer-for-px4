//! Headless video export: steps mpv frame by frame into an offscreen FBO,
//! draws the HUD over each frame, reads it back and pipes raw RGBA to ffmpeg.
//! main.zig owns the (hidden) GL window and the Player; this module owns the
//! FBO, the ImGui context used for HUD drawing, the encoder and the loop.
const std = @import("std");
const c = @import("../c.zig").bindings;
const Gl = @import("../gl.zig");
const Player = @import("../player.zig");
const Workspace = @import("../workspace.zig");
const Args = @import("../args.zig").Args;
const encoder = @import("encoder.zig");
const range = @import("range.zig");
const hud = @import("hud.zig");
const hud_layout = @import("hud_layout.zig");
const lookup = @import("../telemetry/lookup.zig");

pub const PrepareError = error{
    ExportNeedsVideoFile,
    ExportWithoutTelemetry,
    ExportOffsetUnknown,
    ExportOutputExists,
    ExportOutputDirMissing,
    FfmpegNotFound,
    FfmpegMissingLibx264,
} || std.Io.Dir.StatFileError || std.mem.Allocator.Error;

/// Rejects a folder or a .ulg before Workspace.startup, so nothing is scanned.
pub fn checkSource(io: std.Io, path: []const u8) !void {
    if (std.ascii.eqlIgnoreCase(std.Io.Dir.path.extension(path), ".ulg")) {
        std.log.err("--export needs a video file; '{s}' is a ULog (use --ulog)", .{path});
        return error.ExportNeedsVideoFile;
    }
    const stat = std.Io.Dir.cwd().statFile(io, path, .{}) catch |err| {
        std.log.err("cannot open video '{s}': {s}", .{ path, @errorName(err) });
        return err;
    };
    if (stat.kind == .directory) {
        std.log.err("--export needs a video file, not a folder: {s}", .{path});
        return error.ExportNeedsVideoFile;
    }
}

/// After Workspace.startup: checks telemetry, applies --offset (or requires
/// the file-name offset), checks the output path and ffmpeg. Logs the offset
/// source.
pub fn prepare(workspace: *Workspace, options: Args, io: std.Io, gpa: std.mem.Allocator) PrepareError!void {
    if (workspace.session.endUs() == null) {
        if (workspace.message[0] != 0) std.log.err("{s}", .{std.mem.sliceTo(&workspace.message, 0)});
        std.log.err("no telemetry: save the offset in the video name (Ctrl+S in the GUI) or pass --ulog", .{});
        return error.ExportWithoutTelemetry;
    }
    if (options.offset_seconds) |offset| {
        workspace.session.offset_seconds = offset;
        std.log.info("offset: --offset {d:.3} s (overrides filename)", .{offset});
    } else if (workspace.filename_offset_applied) {
        std.log.info("offset: {d:.3} s from the video name", .{workspace.session.offset_seconds});
    } else {
        std.log.err("offset unknown: the video name has no applicable sync suffix; pass --offset S (use --offset 0 to export unsynchronized)", .{});
        return error.ExportOffsetUnknown;
    }

    const output = options.export_path.?;
    const cwd = std.Io.Dir.cwd();
    if (cwd.statFile(io, output, .{})) |_| {
        std.log.err("output already exists (never overwritten): {s}", .{output});
        return error.ExportOutputExists;
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => {
            std.log.err("cannot check output '{s}': {s}", .{ output, @errorName(err) });
            return err;
        },
    }
    const dir = std.Io.Dir.path.dirname(output) orelse ".";
    const dir_ok = if (cwd.statFile(io, dir, .{})) |stat| stat.kind == .directory else |_| false;
    if (!dir_ok) {
        std.log.err("output directory does not exist: {s}", .{dir});
        return error.ExportOutputDirMissing;
    }

    encoder.probe(io, gpa) catch |err| {
        switch (err) {
            error.FfmpegNotFound => std.log.err("ffmpeg not found on PATH (inside 'nix develop' it comes from ffmpeg-headless)", .{}),
            error.FfmpegMissingLibx264 => std.log.err("ffmpeg on PATH has no libx264 encoder", .{}),
            error.OutOfMemory => {},
        }
        return err;
    };
}

pub const Options = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    gl: Gl,
    player: *Player,
    workspace: *const Workspace,
    output_path: []const u8,
    from_seconds: ?f64,
    to_seconds: ?f64,
    /// Where the session's offset came from, for the log (see `prepare`).
    offset_source: OffsetSource,
    timeouts: Timeouts = .{},
};

pub const OffsetSource = enum { filename, option };

pub const Timeouts = struct {
    /// loadfile -> loaded + seekable + video-out-params/dw > 0
    load_s: f64 = 30,
    /// seek -> first new frame (llvmpipe decoding from a keyframe is slow)
    first_frame_s: f64 = 30,
    /// frame-step -> new frame
    step_s: f64 = 10,
    /// A new frame was rendered but time-pos stayed put this long: a stalled step.
    settle_s: f64 = 1,
};

pub const Summary = struct { frames: u64, first_pts: f64, last_pts: f64, wall_seconds: f64 };

pub const RunError = error{
    Interrupted,
    VideoLoadFailed,
    VideoLoadTimeout,
    ExportRangeEmpty,
    FirstFrameTimeout,
    StepTimeout,
    TimeNotAdvancing,
    FramebufferIncomplete,
    OutputTooLarge,
    EncoderFailed,
    EncoderStartFailed,
    ImguiContextCreationFailed,
    ImguiOpenGLInitializationFailed,
    FontLoadFailed,
} || std.mem.Allocator.Error;

const State = struct {
    gl: Gl,
    player: *Player,
    /// While loading (size unknown) a small placeholder FBO takes mpv's
    /// frames; the default framebuffer is never a render target.
    fbo: Gl.Fbo,

    fn renderPending(self: *State) Player.NextFrame {
        const next = self.player.nextFrame();
        if (!next.update) return next;
        self.gl.bindFbo(self.fbo);
        self.gl.clear_color(0, 0, 0, 1);
        self.gl.clear(Gl.COLOR_BUFFER_BIT);
        self.player.render(.{ .fbo = self.fbo.framebuffer, .width = self.fbo.width, .height = self.fbo.height, .block_for_target_time = false, .poll_update = false });
        c.mpv_render_context_report_swap(self.player.renderer);
        return next;
    }
};

fn now() f64 {
    return c.glfwGetTime();
}

const Awaited = union(enum) { frame: f64, eof, stalled };

/// Waits until a new (not redraw/repeat) frame has been rendered into the FBO
/// and `time-pos` has moved past `after`; returns that PTS. Redraws are
/// rendered (mpv requires it) but never counted. After a seek, pass the
/// restart count from before it: mpv may first hand over the stale pre-seek
/// frame (flagged new, time-pos = seek target), and only the playback-restart
/// event guarantees the last rendered frame is the seek's first frame and
/// time-pos is its PTS.
fn awaitFrame(state: *State, timeout_s: f64, settle_s: f64, after: ?f64, restarts_before: ?u64, timeout_error: RunError) RunError!Awaited {
    const deadline = now() + timeout_s;
    var rendered_new_at: ?f64 = null;
    while (true) {
        if (interrupted()) return error.Interrupted;
        state.player.pollEvents();
        if (state.player.errorMessage().len != 0) return error.VideoLoadFailed;
        const next = state.renderPending();
        if (next.update and next.new_frame) rendered_new_at = now();
        const restarted = if (restarts_before) |n| state.player.playback_restarts > n else true;
        if (rendered_new_at) |at| if (!state.player.seeking and restarted) {
            if (state.player.getDouble("time-pos")) |pts| {
                if (after == null or pts > after.? + 1e-6) return .{ .frame = pts };
            }
            if (!next.update and now() - at > settle_s) return .stalled;
        };
        if (state.player.eof and !next.update and rendered_new_at == null) return .eof;
        if (now() > deadline) return if (state.player.eof) .eof else timeout_error;
        c.glfwWaitEventsTimeout(0.01);
    }
}

fn waitLoaded(state: *State, timeout_s: f64) RunError!void {
    const deadline = now() + timeout_s;
    while (true) {
        if (interrupted()) return error.Interrupted;
        state.player.pollEvents();
        if (state.player.errorMessage().len != 0) {
            std.log.err("video load failed: {s}", .{state.player.errorMessage()});
            return error.VideoLoadFailed;
        }
        _ = state.renderPending();
        // The restart event means the loaded file's first frame was rendered:
        // seeking before that has produced all-black renders under llvmpipe.
        if (state.player.loaded and state.player.seekable and state.player.playback_restarts > 0 and (state.player.getInt("video-out-params/dw") orelse 0) > 0) return;
        if (now() > deadline) return error.VideoLoadTimeout;
        c.glfwWaitEventsTimeout(0.01);
    }
}

// Signals -----------------------------------------------------------------

var interrupt_flag = std.atomic.Value(bool).init(false);

fn interrupted() bool {
    return interrupt_flag.load(.acquire);
}

fn onInterrupt(_: std.posix.SIG) callconv(.c) void {
    // A second Ctrl-C exits at once.
    if (interrupt_flag.swap(true, .acq_rel)) std.process.exit(130);
}

/// SIGPIPE is ignored so a write to a dead ffmpeg returns BrokenPipe instead of
/// killing the process; SIGINT/SIGTERM request an orderly stop.
fn installSignals() void {
    std.posix.sigaction(.PIPE, &.{ .handler = .{ .handler = std.posix.SIG.IGN }, .mask = std.posix.sigemptyset(), .flags = 0 }, null);
    const action: std.posix.Sigaction = .{ .handler = .{ .handler = onInterrupt }, .mask = std.posix.sigemptyset(), .flags = 0 };
    std.posix.sigaction(.INT, &action, null);
    std.posix.sigaction(.TERM, &action, null);
}

// Run ---------------------------------------------------------------------

fn deleteOutput(io: std.Io, path: []const u8) void {
    std.Io.Dir.cwd().deleteFile(io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => std.log.err("could not delete incomplete output '{s}': {s}", .{ path, @errorName(err) }),
    };
}

fn logExit(term: std.process.Child.Term) void {
    switch (term) {
        .exited => |code| std.log.err("ffmpeg exited with code {d} (see its messages above)", .{code}),
        .signal => |sig| std.log.err("ffmpeg was killed by signal {d}", .{@backingInt(sig)}),
        else => std.log.err("ffmpeg stopped abnormally", .{}),
    }
}

pub fn run(options: Options) RunError!Summary {
    installSignals();
    const io = options.io;
    const player = options.player;
    const gl = options.gl;
    const video = options.workspace.videoPath().?;
    const wall_start = now();

    // A. load
    const placeholder = try gl.createFbo(64, 64);
    var state: State = .{ .gl = gl, .player = player, .fbo = placeholder };
    player.load(video);
    waitLoaded(&state, options.timeouts.load_s) catch |err| {
        gl.destroyFbo(placeholder);
        return err;
    };
    gl.destroyFbo(placeholder);

    // B. geometry, range and frame rate
    var max_renderbuffer: c_int = 0;
    gl.get_integerv(Gl.MAX_RENDERBUFFER_SIZE, &max_renderbuffer);
    const size = try range.outputSize(player.getInt("video-out-params/dw") orelse 0, player.getInt("video-out-params/dh") orelse 0, player.getInt("video-out-params/rotate") orelse 0, max_renderbuffer);
    const duration = player.getDouble("duration") orelse return error.VideoLoadFailed;
    const r = range.resolve(options.from_seconds, options.to_seconds, duration) catch |err| {
        std.log.err("export range is empty: --from {d:.3} s, video ends at {d:.3} s", .{ options.from_seconds orelse 0, duration });
        return err;
    };
    if (options.to_seconds) |to| if (to > duration) std.log.info("export: --to {d:.3} s is past the end; exporting to the end ({d:.3} s)", .{ to, duration });
    const container_fps = player.getDouble("container-fps");
    const fps = range.chooseFps(container_fps, player.getDouble("estimated-vf-fps"));
    if (fps != container_fps) std.log.warn("export: container frame rate unavailable; using {d:.3} fps", .{fps});
    const width: c_int = @intCast(size.width);
    const height: c_int = @intCast(size.height);

    // C. offscreen target and pixel buffer
    const fbo = try gl.createFbo(width, height);
    defer gl.destroyFbo(fbo);
    state.fbo = fbo;
    const pixels = try options.gpa.alloc(u8, @as(usize, size.width) * size.height * 4);
    defer options.gpa.free(pixels);

    // ImGui only as a draw-list renderer: no platform backend, no windows.
    const imgui = c.ImGui_CreateContext(null) orelse return error.ImguiContextCreationFailed;
    defer c.ImGui_DestroyContext(imgui);
    const imgui_io = c.ImGui_GetIO();
    imgui_io.*.IniFilename = null;
    imgui_io.*.LogFilename = null;
    imgui_io.*.DisplaySize = .{ .x = @floatFromInt(size.width), .y = @floatFromInt(size.height) };
    imgui_io.*.DisplayFramebufferScale = .{ .x = 1, .y = 1 };
    imgui_io.*.DeltaTime = @floatCast(1.0 / fps);
    const font = try hud.loadFont(imgui_io.*.Fonts);
    if (!c.cImGui_ImplOpenGL3_InitEx("#version 330 core")) return error.ImguiOpenGLInitializationFailed;
    defer c.cImGui_ImplOpenGL3_Shutdown();
    const hud_rect: hud.Rect = .{ .x = 0, .y = 0, .w = @floatFromInt(size.width), .h = @floatFromInt(size.height) };
    // The GPS path does not change during an export: bounds and projection once.
    const session = &options.workspace.session;
    const layout = hud_layout.compute(hud_rect);
    const path_view: ?hud.PathView = if (session.position) |stream| try hud.PathView.init(options.gpa, stream.samples, layout.minimap, layout.unit) else null;
    defer if (path_view) |view| view.deinit(options.gpa);

    // D/E. seek and first frame. Seeking even to 0 makes mpv deliver the first
    // frame anew, now into the FBO.
    const restarts = player.playback_restarts;
    player.seekAbsolute(r.from);
    const first_pts = switch (try awaitFrame(&state, options.timeouts.first_frame_s, options.timeouts.settle_s, r.from - range.hr_seek_tolerance - 1e-6, restarts, error.FirstFrameTimeout)) {
        .frame => |pts| pts,
        .eof, .stalled => {
            std.log.err("export range is empty: no frame at or after {d:.3} s", .{r.from});
            return error.ExportRangeEmpty;
        },
    };
    if (!range.includes(r, first_pts)) {
        std.log.err("export range is empty: the first frame after {d:.3} s is at {d:.3} s, past {d:.3} s", .{ r.from, first_pts, r.to });
        return error.ExportRangeEmpty;
    }

    const offset = options.workspace.session.offset_seconds;
    const ulog = if (options.workspace.log_source.active_path) |p| std.Io.Dir.path.stem(p) else "-";
    std.log.info("export: {s} -> {s}; {d}x{d} @ {d:.3} fps; video {d:.3}-{d:.3} s; offset {s}{d:.3} s ({s}); ULog {s}", .{ video, options.output_path, size.width, size.height, fps, r.from, r.to, if (offset < 0) "-" else "+", @abs(offset), switch (options.offset_source) {
        .filename => "filename",
        .option => "--offset",
    }, ulog });

    // F. encoder, with audio aligned to the first frame actually exported
    var arena_state = std.heap.ArenaAllocator.init(options.gpa);
    defer arena_state.deinit();
    const audio = range.audioWindow(first_pts, r, options.to_seconds != null);
    const argv = try encoder.buildArgv(arena_state.allocator(), .{
        .width = size.width,
        .height = size.height,
        .fps = fps,
        .source_path = video,
        .audio_start_s = audio.start,
        .audio_duration_s = audio.duration,
        .output_path = options.output_path,
    });
    var enc = try encoder.Encoder.start(io, argv);

    // G. loop
    var pts = first_pts;
    var last_pts = first_pts;
    var frames: u64 = 0;
    const loop_start = now();
    const expected = range.expectedFrames(r, fps);
    const progress_interval_s = 2;
    var next_progress = loop_start + progress_interval_s;
    const outcome: union(enum) { done, interrupted, broken_pipe, failed: RunError } = loop: {
        var stuck: u32 = 0;
        while (range.includes(r, pts)) {
            if (interrupted()) break :loop .interrupted;
            // mpv render -> bindFbo -> ImGui render -> readback, for every frame.
            c.cImGui_ImplOpenGL3_NewFrame();
            c.ImGui_NewFrame();
            hud.draw(c.ImGui_GetForegroundDrawList(), font, hud_rect, .{
                .snapshot = options.workspace.session.snapshot(pts),
                .log_time_s = pts + options.workspace.session.offset_seconds,
                .path = if (path_view) |*view| view else null,
                .target_us = lookup.targetTime(session.origin_us, pts, session.offset_seconds),
            });
            c.ImGui_Render();
            gl.bindFbo(fbo);
            c.cImGui_ImplOpenGL3_RenderDrawData(c.ImGui_GetDrawData());
            gl.readPixels(fbo, pixels);
            enc.writeFrame(pixels) catch |err| break :loop switch (err) {
                error.BrokenPipe => .broken_pipe,
                error.WriteFailed => .{ .failed = error.EncoderFailed },
            };
            frames += 1;
            last_pts = pts;
            const t = now();
            if (t >= next_progress) {
                next_progress = t + progress_interval_s;
                const elapsed = t - loop_start;
                const rate = @as(f64, @floatFromInt(frames)) / elapsed;
                const eta: ?f64 = if (rate > 0 and expected > frames) @as(f64, @floatFromInt(expected - frames)) / rate else if (expected <= frames) 0 else null;
                var buf: [160]u8 = undefined;
                std.log.info("{s}", .{range.formatProgress(&buf, frames, expected, pts, rate, eta)});
            }
            const last = pts;
            while (true) {
                if (!player.frameStep()) break :loop .{ .failed = error.VideoLoadFailed };
                const next = awaitFrame(&state, options.timeouts.step_s, options.timeouts.settle_s, last, null, error.StepTimeout) catch |err| break :loop switch (err) {
                    error.Interrupted => .interrupted,
                    else => .{ .failed = err },
                };
                switch (next) {
                    .frame => |p| {
                        pts = p;
                        break;
                    },
                    .eof => break :loop .done,
                    .stalled => {
                        stuck += 1;
                        if (stuck >= 3) break :loop .{ .failed = error.TimeNotAdvancing };
                    },
                }
            }
            stuck = 0;
        }
        break :loop .done;
    };

    // H. finish
    switch (outcome) {
        .done => {
            const term = enc.finish() catch {
                deleteOutput(io, options.output_path);
                return error.EncoderFailed;
            };
            if (term != .exited or term.exited != 0) {
                logExit(term);
                deleteOutput(io, options.output_path);
                return error.EncoderFailed;
            }
            const loop_seconds = now() - loop_start;
            std.log.info("export: done, {d} frames ({d:.3}-{d:.3} s) in {d:.1} s ({d:.1} fps); ffmpeg exit 0", .{ frames, first_pts, last_pts, loop_seconds, @as(f64, @floatFromInt(frames)) / @max(loop_seconds, 1e-9) });
            return .{ .frames = frames, .first_pts = first_pts, .last_pts = last_pts, .wall_seconds = now() - wall_start };
        },
        .interrupted => {
            // With --to, -shortest already ends the output at the last frame.
            _ = (if (options.to_seconds != null) enc.finish() else enc.interrupt()) catch {};
            std.log.warn("export: interrupted after {d} frames; partial output kept: {s}", .{ frames, options.output_path });
            return error.Interrupted;
        },
        .broken_pipe => {
            const term = enc.finish() catch {
                deleteOutput(io, options.output_path);
                return error.EncoderFailed;
            };
            logExit(term);
            deleteOutput(io, options.output_path);
            return error.EncoderFailed;
        },
        .failed => |err| {
            enc.abort();
            deleteOutput(io, options.output_path);
            return err;
        },
    }
}
