//! Builds the programs that castor puts into an ISO image, for each architecture. The program castor holds them.
const std = @import("std");

const Architecture = struct {
    /// The name that OCI uses.
    name: []const u8,
    cpu: std.Target.Cpu.Arch,
};

const architectures = [_]Architecture{ .{ .name = "amd64", .cpu = .x86_64 }, .{ .name = "arm64", .cpu = .aarch64 } };

/// Gives the module the bytes of each program, such as `@embedFile("stub_amd64")`.
pub fn add(b: *std.Build, module: *std.Build.Module) void {
    for (architectures) |architecture| {
        for ([_][]const u8{ "stub", "installer" }) |name| add_program(b, module, architecture, name, .uefi);
        add_program(b, module, architecture, "init", .linux);
    }
}

fn add_program(b: *std.Build, module: *std.Build.Module, architecture: Architecture, name: []const u8, system: std.Target.Os.Tag) void {
    const target = b.resolveTargetQuery(.{ .cpu_arch = architecture.cpu, .os_tag = system, .abi = if (system == .linux) .musl else null });
    // One mode for each build of castor, so that the same files give the same ISO image.
    const optimize: std.builtin.OptimizeMode = .ReleaseSmall;
    const root = b.createModule(.{ .root_source_file = b.path(b.fmt("src/io/boot_programs/{s}.zig", .{name})), .target = target, .optimize = optimize, .strip = true });
    if (std.mem.eql(u8, name, "installer")) {
        const disk = b.createModule(.{ .root_source_file = b.path("src/disk/disk.zig"), .target = target, .optimize = optimize });
        // Without its C code, which cannot run in firmware.
        disk.addImport("stdx", b.dependency("stdx", .{ .target = target, .release = true, .crypto = false }).module("stdx"));
        root.addImport("disk", disk);
    }
    const full_name = b.fmt("{s}_{s}", .{ name, architecture.name });
    const program = b.addExecutable(.{ .name = full_name, .root_module = root });
    if (system == .linux) program.setLinkerScript(b.path("build/init.ld"));
    module.addAnonymousImport(full_name, .{ .root_source_file = program.getEmittedBin() });
}
