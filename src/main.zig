const std = @import("std");
const c = @import("c.zig").bindings;
const Gl = @import("gl.zig");
const Ui = @import("ui.zig");

fn glfwError(code: c_int, description: [*c]const u8) callconv(.c) void {
    std.log.err("GLFW ({d}): {s}", .{ code, if (description != null) std.mem.span(description) else "unknown error" });
}

pub fn main(init: std.process.Init) !void {
    // A bounded run exercises real rendering and orderly shutdown without
    // requiring UI automation or screenshots.
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var smoke_test = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--smoke-test")) {
            smoke_test = true;
        } else {
            std.log.err("Unknown argument: {s}. Supported: --smoke-test", .{arg});
            return error.InvalidArgument;
        }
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

    const context = c.ImGui_CreateContext(null) orelse return error.ImguiContextCreationFailed;
    defer c.ImGui_DestroyContext(context);
    const io = c.ImGui_GetIO();
    io.*.IniFilename = null;
    io.*.ConfigFlags |= c.ImGuiConfigFlags_NavEnableKeyboard;
    c.ImGui_StyleColorsDark(null);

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
    var frames: usize = 0;
    while (c.glfwWindowShouldClose(window) == c.GLFW_FALSE) {
        c.glfwPollEvents();
        var width: c_int = 0;
        var height: c_int = 0;
        c.glfwGetFramebufferSize(window, &width, &height);
        if (width == 0 or height == 0) {
            c.glfwWaitEventsTimeout(0.1);
            continue;
        }

        c.cImGui_ImplOpenGL3_NewFrame();
        c.cImGui_ImplGlfw_NewFrame();
        c.ImGui_NewFrame();
        if (ui.draw()) c.glfwSetWindowShouldClose(window, c.GLFW_TRUE);
        c.ImGui_Render();

        gl.clearFramebuffer(width, height);
        // Milestone 2 will render video here, before the UI overlay.
        c.cImGui_ImplOpenGL3_RenderDrawData(c.ImGui_GetDrawData());
        c.glfwSwapBuffers(window);
        frames += 1;
        if (smoke_test and frames >= 60) break;
    }
    if (smoke_test) std.log.info("Smoke test rendered {d} frames; shutting down", .{frames});
}
