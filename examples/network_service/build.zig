//! `zig build run` declares the network of each customer in requests.jsonl.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const castor = b.dependency("castor", .{ .target = target, .release = optimize != .Debug, .starlark = true });
    const module = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize });
    module.addImport("castor", castor.module("castor"));
    // The program holds the file, so it needs no folder when it runs.
    module.addAnonymousImport("network.star", .{ .root_source_file = b.path("network.star") });
    const program = b.addExecutable(.{ .name = "network_service", .root_module = module });
    b.installArtifact(program);
    const run = b.addRunArtifact(program);
    run.setCwd(b.path("."));
    b.step("run", "Declare the network of each customer in requests.jsonl").dependOn(&run.step);
}
