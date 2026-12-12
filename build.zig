const std = @import("std");
const cimgui = @import("cimgui_zig");
const Translator = @import("translate_c").Translator;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const imgui_dep = b.dependency("cimgui_zig", .{
        .target = target,
        .optimize = optimize,
        .renderers = &[_]cimgui.Renderer{.opengl3},
    });
    const imgui_lib = imgui_dep.artifact("cimgui");
    const tc: Translator = .init(b.dependency("translate_c", .{}), .{
        .name = "c",
        .c_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
        .link_system_libs = &.{
            .{ .name = "glfw3", .options = .{ .use_pkg_config = .force } },
            .{ .name = "mpv", .options = .{ .use_pkg_config = .force } },
        },
    });
    tc.addIncludePath(imgui_dep.path("dcimgui/master"));
    // The package's GLFW option builds GLFW from source. Compile the exact
    // matching backend here instead, using the system GLFW library.
    const exe = b.addExecutable(.{
        .name = "ulog_syncer",
        // Zig's native linker does not yet handle the .sframe relocations in
        // newer Linux system CRT objects. LLD does.
        .use_lld = true,
        .use_llvm = true,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.root_module.addImport("c", tc.mod);
    exe.root_module.linkLibrary(imgui_lib);
    exe.root_module.addIncludePath(b.path("src"));
    exe.root_module.addIncludePath(imgui_dep.path("dcimgui/master"));
    exe.root_module.linkSystemLibrary("glfw3", .{ .use_pkg_config = .force });
    exe.root_module.linkSystemLibrary("mpv", .{ .use_pkg_config = .force });
    exe.root_module.addCMacro("GLFW_INCLUDE_NONE", "1");
    for ([_][]const u8{
        "dcimgui/master/backends/imgui_impl_glfw.cpp",
        "dcimgui/master/backends/dcimgui_impl_glfw.cpp",
    }) |source| exe.root_module.addCSourceFile(.{ .file = imgui_dep.path(source) });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Run the GLFW/OpenGL ImGui application").dependOn(&run.step);

    const test_step = b.step("test", "Test playback, arguments, telemetry and shortcuts");
    for ([_][]const u8{ "src/args.zig", "src/playback.zig", "src/telemetry_tests.zig", "src/shortcuts.zig", "src/folder.zig", "src/sync_name.zig", "src/export_tests.zig" }) |source| {
        const is_shortcuts = std.mem.eql(u8, source, "src/shortcuts.zig");
        // The shortcuts root imports the translate-c "c" module (GLFW and ImGui
        // headers), which needs libc.
        // The executable gets it transitively from the C++ cimgui artifact;
        // this test module must link it explicitly (required in the nix shell).
        const tests = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(source),
            .target = target,
            .optimize = optimize,
            .link_libc = is_shortcuts,
        }) });
        if (is_shortcuts) {
            tests.root_module.addImport("c", tc.mod);
            tests.root_module.addIncludePath(b.path("src"));
            tests.root_module.addIncludePath(imgui_dep.path("dcimgui/master"));
            tests.root_module.linkSystemLibrary("glfw3", .{ .use_pkg_config = .force });
            tests.root_module.linkSystemLibrary("mpv", .{ .use_pkg_config = .force });
            tests.root_module.addCMacro("GLFW_INCLUDE_NONE", "1");
        }
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }
    const ulog_check = b.addExecutable(.{
        .name = "ulog_check",
        .root_module = b.createModule(.{ .root_source_file = b.path("src/ulog_check.zig"), .target = target, .optimize = optimize }),
    });
    const ulog_run = b.addRunArtifact(ulog_check);
    ulog_run.addPassthruArgs();
    b.step("check-ulog", "List native ULog topics or validate selected telemetry without graphics").dependOn(&ulog_run.step);
}
