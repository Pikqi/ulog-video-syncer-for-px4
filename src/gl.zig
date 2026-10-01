const c = @import("c.zig").bindings;
const Gl = @This();

viewport: *const fn (c_int, c_int, c_int, c_int) callconv(.c) void,
clear_color: *const fn (f32, f32, f32, f32) callconv(.c) void,
clear: *const fn (c_uint) callconv(.c) void,

pub fn init() !Gl {
    return .{
        .viewport = @ptrCast(c.glfwGetProcAddress("glViewport") orelse return error.MissingOpenGLFunction),
        .clear_color = @ptrCast(c.glfwGetProcAddress("glClearColor") orelse return error.MissingOpenGLFunction),
        .clear = @ptrCast(c.glfwGetProcAddress("glClear") orelse return error.MissingOpenGLFunction),
    };
}

pub fn clearFramebuffer(self: Gl, width: c_int, height: c_int) void {
    self.viewport(0, 0, width, height);
    self.clear_color(0.08, 0.09, 0.12, 1.0);
    self.clear(0x00004000); // GL_COLOR_BUFFER_BIT
}
