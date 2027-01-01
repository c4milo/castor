//! The build of castor.
//!
//! - `zig build` installs the program, `zig-out/bin/castor`.
//! - `zig build run -- show <file>` builds the program and runs it.
//! - `zig build test` runs the tests, the lint, the format check and `hook-check`, and compares the output of the examples.
//! - `zig build aws-types -- <models>` writes the types of src/aws from AWS's models. See tools/aws_types.zig.
//! - `zig build aws-regions` prints the regions of src/aws. tools/aws_update.sh runs both.
//! - `zig build cloud-init-types` writes the types of `cloud_config`. See tools/cloud_init/README.md.
//! - `zig build lint` scores cognitive complexity, runs the rules of tools/lint.zig and checks the format.
//! - `zig build lint-commits` checks the commit messages that this branch adds.
//! - `zig build pre-push` runs the lint and the format check.
//! - `zig build hooks` makes git run .githooks/pre-push before each push.
const std = @import("std");
const boot_programs = @import("build/boot_programs.zig");
const commits = @import("build/commits.zig");
const lint = @import("build/lint.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    const is_release = optimize != .Debug;
    const is_dependency = b.pkg_hash.len != 0;
    // rotor runs the HTTP client of the program. The library `aws` sends nothing, so another project does not fetch rotor.
    const colibri = b.dependency("colibri", .{ .target = target, .release = is_release, .rotor = !is_dependency });
    // The options of colibri, so that Zig builds one stdx. A program cannot have two, so each module that needs stdx gets this one.
    const stdx = b.dependency("stdx", .{ .target = target, .release = is_release, .crypto = true }).module("stdx");
    // A module of its own, because a tool prints the regions alone.
    const region = b.createModule(.{ .root_source_file = b.path("src/aws/region.zig"), .target = target, .optimize = optimize });
    const aws = b.addModule("aws", .{ .root_source_file = b.path("src/aws/aws.zig"), .target = target, .optimize = optimize });
    aws.addImport("colibri", colibri.module("colibri"));
    aws.addImport("region", region);
    aws.addImport("stdx", stdx);
    // Another project gets only `aws`, and does not fetch alondra, unless it asks for the module that runs files.
    if (is_dependency and !(b.option(bool, "starlark", "Export the module castor, which runs Starlark files") orelse false)) return;
    // Before the first return for a lazy dependency. The build of the other project needs the module while Zig has not fetched alondra yet.
    const castor = b.addModule("castor", .{ .root_source_file = b.path("src/castor.zig"), .target = target, .optimize = optimize });
    const alondra_package = b.lazyDependency("alondra", .{ .target = target, .optimize = optimize }) orelse return;
    const alondra = alondra_package.module("alondra");
    alondra.addImport("stdx", stdx);
    const create = add_create(b, stdx, target, optimize) orelse return;
    const dique = b.createModule(.{ .root_source_file = b.path("src/dique/dique.zig"), .target = target, .optimize = optimize });
    const oci = b.createModule(.{ .root_source_file = b.path("src/oci/oci.zig"), .target = target, .optimize = optimize });
    oci.addImport("stdx", stdx);
    const disk = b.createModule(.{ .root_source_file = b.path("src/disk/disk.zig"), .target = target, .optimize = optimize });
    disk.addImport("stdx", stdx);
    const boot = b.createModule(.{ .root_source_file = b.path("src/boot/boot.zig"), .target = target, .optimize = optimize });
    boot.addImport("disk", disk);
    boot.addImport("oci", oci);
    boot.addImport("stdx", stdx);
    const secret_file = b.createModule(.{ .root_source_file = b.path("src/secret_file/secret_file.zig"), .target = target, .optimize = optimize });
    secret_file.addImport("stdx", stdx);
    // Modules of their own, because they know nothing about castor.
    const redfish = b.createModule(.{ .root_source_file = b.path("src/redfish/redfish.zig"), .target = target, .optimize = optimize });
    redfish.addImport("colibri", colibri.module("colibri"));
    const uikit = b.createModule(.{ .root_source_file = b.path("src/uikit/uikit.zig"), .target = target, .optimize = optimize });
    uikit.addImport("dique", dique);
    castor.addImport("alondra", alondra);
    castor.addImport("aws", aws);
    castor.addImport("boot", boot);
    castor.addImport("colibri", colibri.module("colibri"));
    castor.addImport("create_run", create.run);
    castor.addImport("create_workflow", create.workflow);
    castor.addImport("dique", dique);
    castor.addImport("hormiga", create.hormiga);
    castor.addImport("oci", oci);
    castor.addImport("stdx", stdx);
    castor.addImport("uikit", uikit);
    if (is_dependency) return;
    const io = b.createModule(.{ .root_source_file = b.path("src/io/io.zig"), .target = target, .optimize = optimize });
    io.addImport("alondra", alondra);
    io.addImport("aws", aws);
    io.addImport("boot", boot);
    io.addImport("castor", castor);
    io.addImport("colibri", colibri.module("colibri"));
    io.addImport("oci", oci);
    io.addImport("redfish", redfish);
    io.addImport("secret_file", secret_file);
    io.addImport("stdx", stdx);
    boot_programs.add(b, io);
    const program = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize });
    program.addImport("alondra", alondra);
    program.addImport("castor", castor);
    program.addImport("io", io);
    program.addImport("redfish", redfish);
    program.addImport("secret_file", secret_file);
    program.addImport("stdx", stdx);

    const executable = b.addExecutable(.{ .name = "castor", .root_module = program });
    b.installArtifact(executable);
    const run = b.addRunArtifact(executable);
    if (b.args) |arguments| run.addArgs(arguments);
    b.step("run", "Run castor").dependOn(&run.step);

    const calls = b.createModule(.{ .root_source_file = b.path("src/aws/test/calls_test.zig"), .target = target, .optimize = optimize });
    calls.addImport("aws", aws);
    calls.addImport("stdx", stdx);
    const fake = b.createModule(.{ .root_source_file = b.path("src/aws/test/fake/fake.zig"), .target = target, .optimize = optimize });
    fake.addImport("aws", aws);
    fake.addImport("stdx", stdx);
    calls.addImport("fake", fake);

    const test_step = b.step("test", "Run the tests, the lint and the format check");
    const castor_tests = b.createModule(.{ .root_source_file = b.path("test/tests.zig"), .target = target, .optimize = optimize });
    castor_tests.addImport("aws", aws);
    castor_tests.addImport("boot", boot);
    castor_tests.addImport("castor", castor);
    castor_tests.addImport("fake", fake);
    castor_tests.addImport("oci", oci);
    castor_tests.addImport("stdx", stdx);
    const secret_file_tests = b.createModule(.{ .root_source_file = b.path("test/secret_file_test.zig"), .target = target, .optimize = optimize });
    secret_file_tests.addImport("secret_file", secret_file);
    secret_file_tests.addImport("stdx", stdx);
    const redfish_sessions = b.createModule(.{ .root_source_file = b.path("test/redfish_session_test.zig"), .target = target, .optimize = optimize });
    redfish_sessions.addImport("redfish", redfish);
    const aws_limits = b.createModule(.{ .root_source_file = b.path("test/aws_limits_test.zig"), .target = target, .optimize = optimize });
    aws_limits.addAnonymousImport("limits", .{ .root_source_file = b.path("src/limits.zig"), .imports = &.{.{ .name = "dique", .module = dique }} });
    // The files of the types, because the module `aws` does not export each type that has limits.
    for ([_][]const u8{ "auto_scaling", "elastic_load_balancing_v2", "iam" }) |service| {
        aws_limits.addAnonymousImport(b.fmt("{s}_types", .{service}), .{ .root_source_file = b.path(b.fmt("src/aws/{s}/types.zig", .{service})) });
    }
    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose name has this text") orelse &.{};
    for ([_]*std.Build.Module{ castor, castor_tests, io, program, dique, uikit, oci, redfish, redfish_sessions, secret_file, secret_file_tests, disk, boot, region, aws, aws_limits, calls, fake }) |module| {
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module, .filters = filters })).step);
    }
    add_example_checks(b, test_step, executable);
    const command_test = b.addSystemCommand(&.{"bash"});
    command_test.addFileArg(b.path("test/command_test.sh"));
    command_test.addFileArg(executable.getEmittedBin());
    command_test.expectExitCode(0);
    test_step.dependOn(&command_test.step);
    const secrets_test = b.addSystemCommand(&.{"bash"});
    secrets_test.addFileArg(b.path("test/secrets_test.sh"));
    secrets_test.addFileArg(executable.getEmittedBin());
    const terminal = b.addExecutable(.{ .name = "terminal", .root_module = b.createModule(.{ .root_source_file = b.path("test/terminal.zig"), .target = target, .optimize = optimize, .link_libc = true }) });
    secrets_test.addFileArg(terminal.getEmittedBin());
    secrets_test.expectExitCode(0);
    test_step.dependOn(&secrets_test.step);

    const bmc = b.addExecutable(.{ .name = "fake_bmc", .root_module = b.createModule(.{ .root_source_file = b.path("test/fake_bmc_server.zig"), .target = target, .optimize = optimize }) });
    bmc.root_module.addImport("colibri", colibri.module("colibri"));
    bmc.root_module.addImport("redfish", redfish);
    bmc.root_module.addImport("stdx", stdx);
    for ([_][]const u8{ "server.pem", "key.pem" }) |name| bmc.root_module.addAnonymousImport(name, .{ .root_source_file = b.path(b.fmt("src/io/test_tls/{s}", .{name})) });
    const redfish_test = b.addSystemCommand(&.{"bash"});
    redfish_test.addFileArg(b.path("test/redfish_test.sh"));
    redfish_test.addFileArg(executable.getEmittedBin());
    redfish_test.addFileArg(bmc.getEmittedBin());
    const fake_ec2 = b.addExecutable(.{ .name = "fake_ec2", .root_module = b.createModule(.{ .root_source_file = b.path("test/fake_ec2_server.zig"), .target = target, .optimize = optimize }) });
    redfish_test.addFileArg(fake_ec2.getEmittedBin());
    redfish_test.addDirectoryArg(b.path("src/io/test_tls"));
    redfish_test.expectExitCode(0);
    test_step.dependOn(&redfish_test.step);

    add_aws_types(b, test_step, filters);
    add_cloud_init_types(b, test_step, filters);
    const print_regions = b.addExecutable(.{
        .name = "aws_regions",
        .root_module = b.createModule(.{ .root_source_file = b.path("tools/aws_regions.zig"), .target = target, .optimize = optimize }),
    });
    print_regions.root_module.addImport("region", region);
    test_step.dependOn(&print_regions.step);
    b.step("aws-regions", "Print the regions of src/aws").dependOn(&b.addRunArtifact(print_regions).step);

    const pepegrillo = b.lazyDependency("pepegrillo", .{}) orelse return;
    const tools = lint.add(b, pepegrillo.module("pepegrillo"));
    commits.add_lint(b, tools.commit_lint);
    commits.add_hooks(b);
    test_step.dependOn(commits.add_hook_check(b, pepegrillo));
    test_step.dependOn(tools.step);
    b.step("pre-push", "Run the quick checks that .githooks/pre-push runs").dependOn(tools.step);
}

/// The modules of the workflow that creates a resource.
const Create = struct { hormiga: *std.Build.Module, run: *std.Build.Module, workflow: *std.Build.Module };

/// Null until Zig has fetched hormiga and oruga. Zig then runs `build` again.
fn add_create(b: *std.Build, stdx: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) ?Create {
    const hormiga_package = b.lazyDependency("hormiga", .{ .target = target, .optimize = optimize });
    // oruga runs during the build, so it takes the target of the host.
    const oruga_package = b.lazyDependency("oruga", .{ .target = b.graph.host });
    const oruga_build = b.lazyImport(@This(), "oruga") orelse return null;
    const oruga = oruga_package orelse return null;
    const hormiga = (hormiga_package orelse return null).module("hormiga");
    hormiga.addImport("stdx", stdx);
    const run = b.createModule(.{ .root_source_file = b.path("src/apply/create_run.zig"), .target = target, .optimize = optimize });
    run.addImport("hormiga", hormiga);
    // The file that oruga writes is in the cache of Zig, so it can import only modules.
    const workflow = b.createModule(.{ .root_source_file = oruga_build.generate(b, oruga, b.path("src/apply/create_workflow.zig")), .target = target, .optimize = optimize });
    workflow.addImport("create_run", run);
    workflow.addImport("oruga", oruga.module("oruga"));
    return .{ .hormiga = hormiga, .run = run, .workflow = workflow };
}

/// Each folder in src/aws whose types.zig and outputs.zig come from its operations.zon.
const aws_services = [_][]const u8{ "auto_scaling", "ec2", "elastic_load_balancing_v2", "iam", "sts" };

fn add_aws_types(b: *std.Build, test_step: *std.Build.Step, filters: []const []const u8) void {
    const step = b.step("aws-types", "Write the types of src/aws from AWS's models");
    const generator = b.addExecutable(.{
        .name = "aws_types",
        .root_module = b.createModule(.{ .root_source_file = b.path("tools/aws_types.zig"), .target = b.graph.host, .optimize = .Debug }),
    });
    generator.root_module.addAnonymousImport("parameter_name", .{ .root_source_file = b.path("src/aws/parameter_name.zig") });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = generator.root_module, .filters = filters })).step);
    for (aws_services) |service| {
        const run = b.addRunArtifact(generator);
        // The tool writes types.zig and outputs.zig in the source tree, and the build does not know these files.
        run.has_side_effects = true;
        if (b.args) |arguments| run.addArgs(arguments);
        run.addFileArg(b.path(b.fmt("src/aws/{s}/operations.zon", .{service})));
        for ([_][]const u8{ "types", "outputs" }) |name| run.addArg(b.pathFromRoot(b.fmt("src/aws/{s}/{s}.zig", .{ service, name })));
        step.dependOn(&run.step);
    }
}

fn add_cloud_init_types(b: *std.Build, test_step: *std.Build.Step, filters: []const []const u8) void {
    const generator = b.addExecutable(.{
        .name = "cloud_init_types",
        .root_module = b.createModule(.{ .root_source_file = b.path("tools/cloud_init/generator.zig"), .target = b.graph.host, .optimize = .Debug }),
    });
    generator.root_module.addAnonymousImport("constraint", .{ .root_source_file = b.path("src/builtin/cloud_init/constraint.zig") });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = generator.root_module, .filters = filters })).step);
    const run = b.addRunArtifact(generator);
    run.addFileArg(b.path("tools/cloud_init/schema-cloud-config-v1.json"));
    const update = b.addUpdateSourceFiles();
    for ([_][]const u8{ "src/builtin/cloud_init/types.zig", "docs/cloud_init_types.md" }) |path| {
        const output = run.addOutputFileArg(std.fs.path.basename(path));
        update.addCopyFileToSource(output, path);
        const compare = b.addSystemCommand(&.{ "diff", "-u" });
        compare.addFileArg(b.path(path));
        compare.addFileArg(output);
        compare.expectExitCode(0);
        test_step.dependOn(&compare.step);
    }
    b.step("cloud-init-types", "Write the types of cloud_config from the schema of cloud-init").dependOn(&update.step);
}

/// Runs the program on each example, and compares what it prints with the file beside the example.
fn add_example_checks(b: *std.Build, step: *std.Build.Step, executable: *std.Build.Step.Compile) void {
    const format_check = b.addRunArtifact(executable);
    format_check.addArgs(&.{ "fmt", "--check", "examples" });
    format_check.setCwd(b.path("."));
    // The build does not see the files in the folder.
    format_check.has_side_effects = true;
    step.dependOn(&format_check.step);
    for ([_][]const u8{ "instance", "two_accounts", "adopted_network", "network_interface", "masked_values", "database", "bucket", "bucket_names", "subnets", "networks", "network_base", "shared_network", "connected_vpcs", "office_vpn", "ipv6_network", "private_link", "web_application", "web_servers", "network_controls", "github_deploy", "saml_login", "cells", "coreweave", "coreweave_inference", "coreweave_sandbox", "boot_hosts", "environments/production", "environments/staging" }) |name| {
        add_example_check(b, step, executable, name, name, null);
    }
    // The values from JSON give the same resources as those from staging.star.
    add_example_check(b, step, executable, "environments/network", "environments/staging", "environments/staging");
}

/// Compares what the program prints for one example with the file `output_name`. The JSON file
/// `values_name` has the arguments of `main`.
fn add_example_check(b: *std.Build, step: *std.Build.Step, executable: *std.Build.Step.Compile, name: []const u8, output_name: []const u8, values_name: ?[]const u8) void {
    const run = b.addRunArtifact(executable);
    run.addArg("show");
    run.addFileArg(b.path(b.fmt("examples/{s}.star", .{name})));
    if (values_name) |values| {
        run.addArg("--arguments");
        run.addFileArg(b.path(b.fmt("examples/{s}.json", .{values})));
    }
    // The build does not see the files that the example loads.
    run.has_side_effects = true;
    const output = run.captureStdOut(.{});
    const compare = b.addSystemCommand(&.{ "diff", "-u" });
    compare.addFileArg(b.path(b.fmt("examples/{s}.txt", .{output_name})));
    compare.addFileArg(output);
    compare.expectExitCode(0);
    step.dependOn(&compare.step);
}
