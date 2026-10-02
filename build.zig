const std = @import("std");
const cimgui = @import("cimgui_zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const imgui_dep = b.dependency("cimgui_zig", .{
        .target = target,
        .optimize = optimize,
        .renderers = &[_]cimgui.Renderer{.OpenGL3},
    });
    const imgui_lib = imgui_dep.artifact("cimgui");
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
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Run the GLFW/OpenGL ImGui application").dependOn(&run.step);

    const test_step = b.step("test", "Test playback, arguments and telemetry");
    for ([_][]const u8{ "src/args.zig", "src/playback.zig", "src/telemetry_tests.zig" }) |source| {
        const tests = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(source),
            .target = target,
            .optimize = optimize,
        }) });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }
    const check = b.addExecutable(.{
        .name = "telemetry_check",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/telemetry_check.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const check_run = b.addRunArtifact(check);
    if (b.args) |args| check_run.addArgs(args);
    b.step("check-telemetry", "Import and query two real CSV files without graphics").dependOn(&check_run.step);
    const ulog_check = b.addExecutable(.{
        .name = "ulog_check",
        .root_module = b.createModule(.{ .root_source_file = b.path("src/ulog_check.zig"), .target = target, .optimize = optimize }),
    });
    const ulog_run = b.addRunArtifact(ulog_check);
    if (b.args) |args| ulog_run.addArgs(args);
    b.step("check-ulog", "List native ULog topics or validate selected telemetry without graphics").dependOn(&ulog_run.step);
    const reference = b.addExecutable(.{
        .name = "ulog_reference_check",
        .root_module = b.createModule(.{ .root_source_file = b.path("src/ulog_reference_check.zig"), .target = target, .optimize = optimize }),
    });
    const reference_run = b.addRunArtifact(reference);
    if (b.args) |args| reference_run.addArgs(args);
    b.step("compare-ulog-csv", "Compare one native default stream with an offline CSV reference").dependOn(&reference_run.step);
}
