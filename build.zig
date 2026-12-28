const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("zui", .{ .target = target, .optimize = optimize });
    const zui = dep.module("zui");
    if (b.option([]const u8, "sdk", "Apple's SDK, to build for another macOS or processor: $(xcrun --show-sdk-path)")) |sdk| {
        // The same SDL as ZUI's, as it is asked for the same way.
        const sdl = dep.builder.dependency("sdl", .{ .target = target, .optimize = optimize });
        for ([_]*std.Build.Module{ sdl.artifact("SDL3").root_module, sdl.module("sdl3") }) |mod| {
            mod.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
            mod.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System/Library/Frameworks" }) });
            mod.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/lib" }) });
        }
    }

    const counter = b.createModule(.{ .root_source_file = b.path("zui/site/app/src/main.zig"), .imports = &.{.{ .name = "zui", .module = zui }} });
    const pictures = b.createModule(.{
        .root_source_file = b.path("zui/site/examples/pictures.zig"),
        .imports = &.{ .{ .name = "zui", .module = zui }, .{ .name = "counter", .module = counter } },
    });
    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "zui", .module = zui }, .{ .name = "pictures", .module = pictures } },
    });

    const exe = b.addExecutable(.{ .name = "zui-test", .root_module = mod });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Try ZUI here: -- <folder for the results> [--take-over]").dependOn(&run.step);
    b.step("test", "Run the tests").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = mod })).step);
}
