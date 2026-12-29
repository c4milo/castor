//! The build of castor.
//!
//! - `zig build` installs the program, `zig-out/bin/castor`.
//! - `zig build run -- show <file>` builds the program and runs it.
//! - `zig build test` runs the tests, the lint, the format check and `hook-check`, and compares the output of the examples.
//! - `zig build lint` scores cognitive complexity, runs the rules of tools/lint.zig and checks the format.
//! - `zig build lint-commits` checks the commit messages that this branch adds.
//! - `zig build pre-push` runs the lint and the format check.
//! - `zig build hooks` makes git run .githooks/pre-push before each push.
const std = @import("std");
const commits = @import("build/commits.zig");
const lint = @import("build/lint.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    const alondra = b.dependency("alondra", .{ .target = target, .optimize = optimize }).module("alondra");
    const castor = b.createModule(.{ .root_source_file = b.path("src/castor.zig"), .target = target, .optimize = optimize });
    castor.addImport("alondra", alondra);
    const program = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize });
    program.addImport("alondra", alondra);
    program.addImport("castor", castor);

    const executable = b.addExecutable(.{ .name = "castor", .root_module = program });
    b.installArtifact(executable);
    const run = b.addRunArtifact(executable);
    if (b.args) |arguments| run.addArgs(arguments);
    b.step("run", "Run castor").dependOn(&run.step);

    const test_step = b.step("test", "Run the tests, the lint and the format check");
    const failures = b.createModule(.{ .root_source_file = b.path("test/configuration_test.zig"), .target = target, .optimize = optimize });
    failures.addImport("castor", castor);
    const outputs = b.createModule(.{ .root_source_file = b.path("test/show_test.zig"), .target = target, .optimize = optimize });
    outputs.addImport("castor", castor);
    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose name has this text") orelse &.{};
    for ([_]*std.Build.Module{ castor, program, failures, outputs }) |module| {
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module, .filters = filters })).step);
    }
    add_example_checks(b, test_step, executable);

    const pepegrillo = b.lazyDependency("pepegrillo", .{}) orelse return;
    const tools = lint.add(b, pepegrillo.module("pepegrillo"));
    commits.add_lint(b, tools.commit_lint);
    commits.add_hooks(b);
    test_step.dependOn(commits.add_hook_check(b, pepegrillo));
    test_step.dependOn(tools.step);
    b.step("pre-push", "Run the quick checks that .githooks/pre-push runs").dependOn(tools.step);
}

/// Runs the program on each example, and compares what it prints with the file beside the example.
fn add_example_checks(b: *std.Build, step: *std.Build.Step, executable: *std.Build.Step.Compile) void {
    for ([_][]const u8{ "instance", "cells" }) |name| {
        const run = b.addRunArtifact(executable);
        run.addArg("show");
        run.addFileArg(b.path(b.fmt("examples/{s}.star", .{name})));
        // The build does not see the files that the example loads.
        run.has_side_effects = true;
        const output = run.captureStdOut(.{});
        const compare = b.addSystemCommand(&.{ "diff", "-u" });
        compare.addFileArg(b.path(b.fmt("examples/{s}.txt", .{name})));
        compare.addFileArg(output);
        compare.expectExitCode(0);
        step.dependOn(&compare.step);
    }
}
