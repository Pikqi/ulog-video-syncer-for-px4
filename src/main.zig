const std = @import("std");
const c = @import("c.zig").bindings;
const Gl = @import("gl.zig");
const Ui = @import("ui.zig");
const Player = @import("player.zig");
const Shortcuts = @import("shortcuts.zig");
const Args = @import("args.zig").Args;
const Workspace = @import("workspace.zig");
const video_export = @import("export/run.zig");

fn glfwError(code: c_int, description: [*c]const u8) callconv(.c) void {
    std.log.err("GLFW ({d}): {s}", .{ code, if (description != null) std.mem.span(description) else "unknown error" });
}

const usage =
    \\Usage: ulog_syncer [--smoke-test] [--start seconds] [--ulog path] [--] [video-folder-or-log-path]
    \\       ulog_syncer --export out.mp4 [--offset seconds] [--from seconds] [--to seconds] [--ulog path] [--] video
;

pub fn main(init: std.process.Init) !u8 {
    // A bounded run exercises real rendering and orderly shutdown without
    // requiring UI automation or screenshots.
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const options = Args.parse(args[1..]) catch |err| {
        std.log.err(usage, .{});
        return err;
    };
    if (options.export_path != null) return runExport(init, options);

    // Telemetry, folder and filename-sync state resolve before any window
    // exists; the strict startup import fails here without opening one.
    var workspace = Workspace.init(init.gpa, init.io);
    defer workspace.deinit();
    workspace.startup(options) catch |err| {
        if (err == error.ULogStartupImportFailed) std.log.err("{s}", .{std.mem.sliceTo(&workspace.log_source.message, 0)});
        return err;
    };
    const startup_video = workspace.videoPath() != null;

    _ = c.glfwSetErrorCallback(glfwError);
    if (c.glfwInit() == c.GLFW_FALSE) return error.GlfwInitializationFailed;
    defer c.glfwTerminate();

    c.glfwWindowHint(c.GLFW_CONTEXT_VERSION_MAJOR, 3);
    c.glfwWindowHint(c.GLFW_CONTEXT_VERSION_MINOR, 3);
    c.glfwWindowHint(c.GLFW_OPENGL_PROFILE, c.GLFW_OPENGL_CORE_PROFILE);
    const window = c.glfwCreateWindow(1280, 720, "Ulog Syncer", null, null) orelse return error.WindowCreationFailed;
    defer c.glfwDestroyWindow(window);
    c.glfwMakeContextCurrent(window);
    c.glfwSwapInterval(1);
    const gl = try Gl.init();
    var player = try Player.init(.review);
    defer player.deinit();

    const context = c.ImGui_CreateContext(null) orelse return error.ImguiContextCreationFailed;
    defer c.ImGui_DestroyContext(context);
    const io = c.ImGui_GetIO();
    io.*.IniFilename = null;
    io.*.ConfigFlags |= c.ImGuiConfigFlags_NavEnableKeyboard;
    c.ImGui_StyleColorsDark(null);

    var shortcuts: Shortcuts = .{};
    shortcuts.install(window);
    defer shortcuts.uninstall(window);
    if (!c.cImGui_ImplGlfw_InitForOpenGL(window, true)) return error.ImguiGlfwInitializationFailed;
    defer c.cImGui_ImplGlfw_Shutdown();
    if (!c.cImGui_ImplOpenGL3_InitEx("#version 330 core")) return error.ImguiOpenGLInitializationFailed;
    defer c.cImGui_ImplOpenGL3_Shutdown();

    std.log.info("GLFW {s}; OpenGL 3.3 context initialized", .{c.glfwGetVersionString()});
    if (@hasDecl(c, "glfwGetPlatform")) {
        std.log.info("GLFW platform: {s}", .{switch (c.glfwGetPlatform()) {
            c.GLFW_PLATFORM_WAYLAND => "Wayland",
            c.GLFW_PLATFORM_X11 => "X11",
            else => "other",
        }});
    }
    var ui: Ui = .{};
    // A running export child gets SIGINT and up to 5 s to finalize its partial
    // output; then it is killed, so nothing keeps writing after the GUI exits.
    defer ui.export_job.shutdown(workspace.io, 5000);
    // Capture the pristine style (after startup setup) for UI scaling.
    ui.initStyle();
    if (workspace.videoPath()) |path| {
        ui.setPath(path);
        player.load(path);
    }
    var frames: usize = 0;
    var startup_seek = options.start_seconds;
    const smoke_start = c.glfwGetTime();
    while (c.glfwWindowShouldClose(window) == c.GLFW_FALSE) {
        c.glfwPollEvents();
        player.pollEvents();
        // Wait for mpv's load and seekability notifications before seeking once.
        if (startup_seek) |seconds| {
            if (player.loaded and player.seekable and player.duration != null) {
                player.seekAbsolute(seconds);
                startup_seek = null;
            }
        }
        if (options.smoke_test) {
            if (player.errorMessage().len != 0) return error.VideoSmokeTestFailed;
            if (c.glfwGetTime() - smoke_start > 15) return error.SmokeTestTimeout;
        }
        var width: c_int = 0;
        var height: c_int = 0;
        c.glfwGetFramebufferSize(window, &width, &height);
        if (width == 0 or height == 0) {
            c.glfwWaitEventsTimeout(0.1);
            continue;
        }

        // Apply the UI scale before NewFrame so fonts and style metrics are
        // consistent for the whole frame.
        ui.applyScale();
        c.cImGui_ImplOpenGL3_NewFrame();
        c.cImGui_ImplGlfw_NewFrame();
        c.ImGui_NewFrame();
        if (ui.draw(&player, &workspace)) c.glfwSetWindowShouldClose(window, c.GLFW_TRUE);
        // WantTextInput is true only while an ImGui text field is active;
        // shortcuts stay responsive while ImGui windows merely hold focus.
        shortcuts.dispatch(&player, &ui, io.*.WantTextInput);
        c.ImGui_Render();

        gl.clearFramebuffer(width, height);
        player.render(.{ .fbo = 0, .width = width, .height = height });
        c.cImGui_ImplOpenGL3_RenderDrawData(c.ImGui_GetDrawData());
        c.glfwSwapBuffers(window);
        c.mpv_render_context_report_swap(player.renderer);
        frames += 1;
        if (options.smoke_test and frames >= 60 and (!startup_video or player.rendered_frames >= 10)) break;
    }
    if (options.smoke_test) std.log.info("Smoke test rendered {d} UI frames, {d} video frames; shutting down", .{ frames, player.rendered_frames });
    return 0;
}

/// `--export`: no GUI loop. A hidden window provides the GL context; the
/// export renders into its own FBO and never swaps buffers.
fn runExport(init: std.process.Init, options: Args) !u8 {
    try video_export.checkSource(init.io, options.path.?);
    var workspace = Workspace.init(init.gpa, init.io);
    defer workspace.deinit();
    workspace.startup(options) catch |err| {
        if (err == error.ULogStartupImportFailed) std.log.err("{s}", .{std.mem.sliceTo(&workspace.log_source.message, 0)});
        return err;
    };
    try video_export.prepare(&workspace, options, init.io, init.gpa);

    _ = c.glfwSetErrorCallback(glfwError);
    if (c.glfwInit() == c.GLFW_FALSE) return error.GlfwInitializationFailed;
    defer c.glfwTerminate();
    c.glfwWindowHint(c.GLFW_CONTEXT_VERSION_MAJOR, 3);
    c.glfwWindowHint(c.GLFW_CONTEXT_VERSION_MINOR, 3);
    c.glfwWindowHint(c.GLFW_OPENGL_PROFILE, c.GLFW_OPENGL_CORE_PROFILE);
    c.glfwWindowHint(c.GLFW_VISIBLE, c.GLFW_FALSE);
    const window = c.glfwCreateWindow(64, 64, "Ulog Syncer export", null, null) orelse return error.WindowCreationFailed;
    defer c.glfwDestroyWindow(window);
    c.glfwMakeContextCurrent(window);
    c.glfwSwapInterval(0);
    const gl = try Gl.init();
    var player = try Player.init(.encode);
    defer player.deinit();

    const summary = video_export.run(.{
        .io = init.io,
        .gpa = init.gpa,
        .gl = gl,
        .player = &player,
        .workspace = &workspace,
        .output_path = options.export_path.?,
        .from_seconds = options.from_seconds,
        .to_seconds = options.to_seconds,
        .offset_source = if (options.offset_seconds != null) .option else .filename,
    }) catch |err| switch (err) {
        error.Interrupted => return 130,
        else => return err,
    };
    std.log.info("export: wrote {d} frames to {s}", .{ summary.frames, options.export_path.? });
    return 0;
}
