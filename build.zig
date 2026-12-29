const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const lib = b.addModule("hono_router", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const tests = b.addTest(.{ .root_module = lib });
    b.step("test", "Run router tests").dependOn(&b.addRunArtifact(tests).step);

    const exe = b.addExecutable(.{
        .name = "hono-router",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "hono_router", .module = lib }},
        }),
    });
    b.installArtifact(exe);
}
