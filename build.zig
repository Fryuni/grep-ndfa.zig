const std = @import("std");
const builtin = @import("builtin");

// Learn more about this file here: https://ziglang.org/learn/build-system
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "main",
        .root_module = mod,
        .use_llvm = builtin.os.tag.isDarwin(),
    });

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the app");

    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());

    if (b.args) |args| {
        run_cmd.addArgs(args);
    }

    const test_filters: []const []const u8 = if (b.option(
        []const u8,
        "test-filter",
        "Run only tests whose names contain this string",
    )) |f| &.{f} else &.{"backreference"};

    const test_exe = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = .Debug,
            .error_tracing = true,
            .stack_check = true,
        }),
        .use_llvm = builtin.os.tag.isDarwin(),
        .filters = test_filters,
        .test_runner = .{
            .mode = .simple,
            .path = b.path("test_runner.zig"),
        },
    });

    b.installArtifact(test_exe);

    const test_step = b.step("test", "Run the tests");
    const test_cmd = b.addRunArtifact(test_exe);
    test_step.dependOn(&test_cmd.step);
    test_cmd.step.dependOn(b.getInstallStep());
}
