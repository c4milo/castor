//! `zig build lint`: the score of cognitive complexity, the rules of tools/lint.zig, and the format.
//!
//! A clean tree cannot show that a check works. So the scorer and the linter each read a second input that
//! breaks their rules, and the build fails when they find nothing there.
const std = @import("std");

/// Never raise it: split the function.
const cognitive_complexity_max = "15";
const source_paths = [_][]const u8{ "build", "src", "test", "tools" };
/// Not the whole folder of the program, because Zig puts the packages of the program there.
const example_paths = [_][]const u8{ "examples/network_service/build.zig", "examples/network_service/build.zig.zon", "examples/network_service/src" };
const document_paths = [_][]const u8{
    "README.md",
    "CONTRIBUTING.md",
    "CODE_OF_CONDUCT.md",
    "SECURITY.md",
    "CLAUDE.md",
    "REVIEW.md",
    ".github/pull_request_template.md",
};

/// One `if` over the limit: five nested ones score 15, and the last scores 1.
const complex_source =
    \\pub fn canary(a: bool, b: bool, c: bool) u32 {
    \\    if (a) {
    \\        if (b) {
    \\            if (c) {
    \\                if (a) {
    \\                    if (b) return 5;
    \\                }
    \\            }
    \\        }
    \\    }
    \\    if (c) return 1;
    \\    return 0;
    \\}
    \\
;

/// One fault for each rule of `rule_names` that reads Zig, and more lines than a file may have.
const faulty_source =
    \\const std = @import("std");
    \\pub fn canary() void {
    \\    _ = std.heap;
    \\    _ = std.posix;
    \\    _ = std.time;
    \\    _ = std.crypto;
    \\    _ = stdx.crypto.jws;
    \\    while (true) {}
    \\    const silence_ns = 1;
    \\}
    \\
++ "//\n" ** 500;

/// Files that break the rule `provider-imports`: two import a file of another provider, and two directly in
/// `src/resources/` import a file and a module of a provider.
const misplaced_imports = [_][2][]const u8{
    .{ "coreweave/canary.zig", "const network = @import(\"../aws/network.zig\");\n" },
    .{ "aws/canary.zig", "const host = @import(\"../new_provider/host.zig\");\n" },
    .{ "canary.zig", "const zone = @import(\"coreweave/zone.zig\");\n" },
    .{ "module_canary.zig", "const aws = @import(\"aws\");\n" },
};

const rule_names = [_][]const u8{ "heap", "io", "determinism", "cryptography", "classical-keys", "unbounded-loop", "file-length", "markdown", "standard-terms", "provider-imports" };

pub const Tools = struct {
    step: *std.Build.Step,
    commit_lint: *std.Build.Step.Compile,
};

pub fn add(b: *std.Build, pepegrillo: *std.Build.Module) Tools {
    const step = b.step("lint", "Check the complexity, the rules, the documents and the format");
    add_complexity(b, step, tool(b, pepegrillo, "tools/cognitive_complexity.zig"));
    add_rules(b, step, tool(b, pepegrillo, "tools/lint.zig"));
    step.dependOn(&b.addFmt(.{ .paths = &(source_paths ++ example_paths ++ .{ "build.zig", "build.zig.zon" }), .check = true }).step);
    const commit_lint = b.addExecutable(.{ .name = "commit_lint", .root_module = tool(b, pepegrillo, "tools/commit_lint.zig") });
    // A clone with no `origin/main` cannot run this tool, so the lint at least compiles it.
    step.dependOn(&commit_lint.step);
    return .{ .step = step, .commit_lint = commit_lint };
}

fn add_complexity(b: *std.Build, step: *std.Build.Step, module: *std.Build.Module) void {
    const program = b.addExecutable(.{ .name = "cognitive_complexity", .root_module = module });
    const score = b.addRunArtifact(program);
    score.addArgs(&.{ "--max", cognitive_complexity_max });
    score.addFileArg(b.path("build.zig"));
    for (source_paths) |path| score.addDirectoryArg(b.path(path));
    step.dependOn(&score.step);

    const canary = b.addRunArtifact(program);
    canary.addArgs(&.{ "--max", cognitive_complexity_max });
    canary.addFileArg(b.addWriteFiles().add("canary.zig", complex_source));
    canary.expectExitCode(1);
    canary.addCheck(.{ .expect_stdout_match = "scored 16 (max 15)" });
    step.dependOn(&canary.step);
}

fn add_rules(b: *std.Build, step: *std.Build.Step, module: *std.Build.Module) void {
    const program = b.addExecutable(.{ .name = "lint", .root_module = module });
    const rules = b.addRunArtifact(program);
    for (source_paths) |path| rules.addDirectoryArg(b.path(path));
    for (document_paths) |path| rules.addFileArg(b.path(path));
    rules.addDirectoryArg(b.path("docs"));
    step.dependOn(&rules.step);

    const tree = b.addWriteFiles();
    _ = tree.add("src/canary.zig", faulty_source);
    _ = tree.add("canary.md", "# canary\n\n```\ncode\n```\n");
    const canary = b.addRunArtifact(program);
    canary.addDirectoryArg(tree.getDirectory());
    canary.expectExitCode(1);
    for (misplaced_imports) |file| {
        _ = tree.add(b.fmt("src/resources/{s}", .{file[0]}), file[1]);
        canary.addCheck(.{ .expect_stdout_match = b.fmt("src/resources/{s}:1:", .{file[0]}) });
    }
    for (rule_names) |name| canary.addCheck(.{ .expect_stdout_match = b.fmt("[{s}]", .{name}) });
    step.dependOn(&canary.step);
}

fn tool(b: *std.Build, pepegrillo: *std.Build.Module, root: []const u8) *std.Build.Module {
    const module = b.createModule(.{ .root_source_file = b.path(root), .target = b.graph.host, .optimize = .Debug });
    module.addImport("pepegrillo", pepegrillo);
    return module;
}
