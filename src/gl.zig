const std = @import("std");
const c = @import("c.zig").bindings;
const Gl = @This();

pub const FRAMEBUFFER = 0x8D40;
pub const READ_FRAMEBUFFER = 0x8CA8;
pub const RENDERBUFFER = 0x8D41;
pub const RGBA8 = 0x8058;
pub const COLOR_ATTACHMENT0 = 0x8CE0;
pub const FRAMEBUFFER_COMPLETE = 0x8CD5;
pub const RGBA = 0x1908;
pub const UNSIGNED_BYTE = 0x1401;
pub const PACK_ALIGNMENT = 0x0D05;
pub const MAX_RENDERBUFFER_SIZE = 0x84E8;
pub const COLOR_BUFFER_BIT = 0x4000;

viewport: *const fn (c_int, c_int, c_int, c_int) callconv(.c) void,
clear_color: *const fn (f32, f32, f32, f32) callconv(.c) void,
clear: *const fn (c_uint) callconv(.c) void,
gen_framebuffers: *const fn (c_int, [*]c_uint) callconv(.c) void,
delete_framebuffers: *const fn (c_int, [*]const c_uint) callconv(.c) void,
bind_framebuffer: *const fn (c_uint, c_uint) callconv(.c) void,
check_framebuffer_status: *const fn (c_uint) callconv(.c) c_uint,
framebuffer_renderbuffer: *const fn (c_uint, c_uint, c_uint, c_uint) callconv(.c) void,
gen_renderbuffers: *const fn (c_int, [*]c_uint) callconv(.c) void,
delete_renderbuffers: *const fn (c_int, [*]const c_uint) callconv(.c) void,
bind_renderbuffer: *const fn (c_uint, c_uint) callconv(.c) void,
renderbuffer_storage: *const fn (c_uint, c_uint, c_int, c_int) callconv(.c) void,
read_pixels: *const fn (c_int, c_int, c_int, c_int, c_uint, c_uint, ?*anyopaque) callconv(.c) void,
pixel_storei: *const fn (c_uint, c_int) callconv(.c) void,
get_integerv: *const fn (c_uint, *c_int) callconv(.c) void,
get_error: *const fn () callconv(.c) c_uint,

fn load(comptime T: type, name: [*:0]const u8) !T {
    return @ptrCast(c.glfwGetProcAddress(name) orelse return error.MissingOpenGLFunction);
}

pub fn init() !Gl {
    var gl: Gl = undefined;
    const info = @typeInfo(Gl).@"struct";
    inline for (info.field_names, info.field_types) |name, T| {
        @field(gl, name) = try load(T, comptime glName(name));
    }
    return gl;
}

/// `gen_framebuffers` -> "glGenFramebuffers"; `get_integerv` -> "glGetIntegerv".
fn glName(comptime field: []const u8) [:0]const u8 {
    comptime {
        var name: [:0]const u8 = "gl";
        var upper = true;
        for (field) |ch| {
            if (ch == '_') {
                upper = true;
                continue;
            }
            name = name ++ [_]u8{if (upper) ch - 32 else ch};
            upper = false;
        }
        return name;
    }
}

pub fn clearFramebuffer(self: Gl, width: c_int, height: c_int) void {
    self.viewport(0, 0, width, height);
    self.clear_color(0.08, 0.09, 0.12, 1.0);
    self.clear(COLOR_BUFFER_BIT);
}

/// An offscreen RGBA8 color target (video export).
pub const Fbo = struct { framebuffer: c_uint, renderbuffer: c_uint, width: c_int, height: c_int };

/// Checks GL_MAX_RENDERBUFFER_SIZE, creates an RGBA8 renderbuffer attached as
/// COLOR_ATTACHMENT0 and verifies completeness. Leaves the FBO bound.
pub fn createFbo(self: Gl, width: c_int, height: c_int) error{ OutputTooLarge, FramebufferIncomplete }!Fbo {
    var max: c_int = 0;
    self.get_integerv(MAX_RENDERBUFFER_SIZE, &max);
    if (width > max or height > max) return error.OutputTooLarge;
    var fbo: Fbo = .{ .framebuffer = 0, .renderbuffer = 0, .width = width, .height = height };
    self.gen_framebuffers(1, @ptrCast(&fbo.framebuffer));
    self.gen_renderbuffers(1, @ptrCast(&fbo.renderbuffer));
    self.bind_renderbuffer(RENDERBUFFER, fbo.renderbuffer);
    self.renderbuffer_storage(RENDERBUFFER, RGBA8, width, height);
    self.bind_framebuffer(FRAMEBUFFER, fbo.framebuffer);
    self.framebuffer_renderbuffer(FRAMEBUFFER, COLOR_ATTACHMENT0, RENDERBUFFER, fbo.renderbuffer);
    if (self.check_framebuffer_status(FRAMEBUFFER) != FRAMEBUFFER_COMPLETE) {
        self.destroyFbo(fbo);
        return error.FramebufferIncomplete;
    }
    self.bindFbo(fbo);
    return fbo;
}

pub fn destroyFbo(self: Gl, fbo: Fbo) void {
    self.bind_framebuffer(FRAMEBUFFER, 0);
    self.delete_framebuffers(1, @ptrCast(&fbo.framebuffer));
    self.delete_renderbuffers(1, @ptrCast(&fbo.renderbuffer));
}

/// Binds the FBO for drawing and sets the viewport to its size.
pub fn bindFbo(self: Gl, fbo: Fbo) void {
    self.bind_framebuffer(FRAMEBUFFER, fbo.framebuffer);
    self.viewport(0, 0, fbo.width, fbo.height);
}

/// Reads the whole FBO as tightly packed RGBA rows, bottom row first (GL
/// order; ffmpeg flips them). `out.len` must be width * height * 4.
pub fn readPixels(self: Gl, fbo: Fbo, out: []u8) void {
    std.debug.assert(out.len == @as(usize, @intCast(fbo.width)) * @as(usize, @intCast(fbo.height)) * 4);
    self.bind_framebuffer(READ_FRAMEBUFFER, fbo.framebuffer);
    self.pixel_storei(PACK_ALIGNMENT, 1);
    self.read_pixels(0, 0, fbo.width, fbo.height, RGBA, UNSIGNED_BYTE, out.ptr);
}
