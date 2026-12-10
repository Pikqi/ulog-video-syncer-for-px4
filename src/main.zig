const std = @import("std");
const c = @import("c.zig").bindings;
const Gl = @import("gl.zig");
const Ui = @import("ui.zig");
const Player = @import("player.zig");
const Shortcuts = @import("shortcuts.zig");
const Args = @import("args.zig").Args;
const TelemetrySession = @import("telemetry/session.zig");
const Folder = @import("folder.zig");

fn glfwError(code: c_int, description: [*c]const u8) callconv(.c) void {
    std.log.err("GLFW ({d}): {s}", .{ code, if (description != null) std.mem.span(description) else "unknown error" });
}

pub fn main(init: std.process.Init) !void {
    // A bounded run exercises real rendering and orderly shutdown without
    // requiring UI automation or screenshots.
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const options = Args.parse(args[1..]) catch |err| {
        std.log.err("Usage: ulog_syncer [--smoke-test] [--start seconds] [--ulog path] [--] [video-folder-or-log-path]", .{});
        return err;
    };

    var folder: Folder = .{};
    defer folder.deinit(init.gpa);
    var video_path = options.path;
    // An explicit --ulog wins over folder discovery and a positional .ulg
    // file, matching the folder-mode override rule.
    var startup_log = options.ulog;
    var startup_log_explicit = options.ulog != null;
    if (options.path) |path| {
        const stat = try std.Io.Dir.cwd().statFile(init.io, path, .{});
        if (stat.kind == .directory) {
            folder = try Folder.scan(init.io, init.gpa, path);
            video_path = folder.videos.current();
        } else if (Folder.isUlogPath(path)) {
            // A positional ULog is a log, never a video; browsing without a
            // video is a supported mode.
            video_path = null;
            if (startup_log == null) {
                startup_log = path;
                startup_log_explicit = true;
            } else std.log.info("Positional ULog '{s}' ignored; --ulog takes precedence", .{path});
        }
        if (options.start_seconds != null and video_path == null) return error.NoVideoForStartupSeek;
    }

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
    var player = try Player.init();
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
    defer ui.telemetry.deinit(init.gpa);
    // Capture the pristine style (after startup setup) for UI scaling.
    ui.initStyle();
    var telemetry: TelemetrySession = .{ .allocator = init.gpa };
    defer telemetry.deinit();
    if (options.ulog) |path| ui.setPinnedLog(path);
    if (startup_log) |path| {
        // Explicit startup imports (--ulog or a positional .ulg file) remain strict.
        ui.telemetry.setLogPath(path);
        if (!ui.telemetry.log_source.inspect(init.io, init.gpa, path) or !ui.telemetry.log_source.importSelected(init.io, &telemetry)) {
            std.log.err("{s}", .{std.mem.sliceTo(&ui.telemetry.log_source.message, 0)});
            return error.ULogStartupImportFailed;
        }
    }
    // A sync suffix in the video name may import its ULog and set the offset.
    if (video_path) |path| ui.openVideo(&player, &telemetry, init.io, &folder, path);
    if (ui.name_message[0] != 0) std.log.info("{s}", .{std.mem.sliceTo(&ui.name_message, 0)});
    if (ui.telemetry.log_source.active_path == null) if (folder.logs.current()) |path| {
        // Folder browsing allows skipping an unsupported/broken first log
        // using the arrows.
        ui.telemetry.setLogPath(path);
        if (!ui.telemetry.log_source.inspect(init.io, init.gpa, path) or !ui.telemetry.log_source.importSelected(init.io, &telemetry)) {
            std.log.err("{s}", .{std.mem.sliceTo(&ui.telemetry.log_source.message, 0)});
        }
    };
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
        if (ui.draw(&player, &telemetry, init.io, &folder)) c.glfwSetWindowShouldClose(window, c.GLFW_TRUE);
        // WantTextInput is true only while an ImGui text field is active;
        // shortcuts stay responsive while ImGui windows merely hold focus.
        shortcuts.dispatch(&player, &ui, io.*.WantTextInput);
        c.ImGui_Render();

        gl.clearFramebuffer(width, height);
        player.render(width, height);
        c.cImGui_ImplOpenGL3_RenderDrawData(c.ImGui_GetDrawData());
        c.glfwSwapBuffers(window);
        c.mpv_render_context_report_swap(player.renderer);
        frames += 1;
        if (options.smoke_test and frames >= 60 and (video_path == null or player.rendered_frames >= 10)) break;
    }
    if (options.smoke_test) std.log.info("Smoke test rendered {d} UI frames, {d} video frames; shutting down", .{ frames, player.rendered_frames });
}
