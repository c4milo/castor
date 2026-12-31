//! Tells from the first bytes of a program whether Linux can run it on an architecture.
const std = @import("std");
const oci = @import("oci.zig");

const elf = std.elf;

/// The bytes that `check` needs. A shorter file has fewer.
pub const header_bytes = 20;

pub const Problem = union(enum) {
    not_a_program,
    /// A file that starts with `#!`. It runs only when the image has its interpreter.
    script,
    /// An ELF file for another processor.
    other_architecture,
};

/// Returns null when the file is an ELF program for the architecture.
pub fn check(header: []const u8, architecture: oci.Architecture) ?Problem {
    if (std.mem.startsWith(u8, header, "#!")) return .script;
    if (header.len < header_bytes or !std.mem.startsWith(u8, header, elf.MAGIC)) return .not_a_program;
    // Both architectures have 64 bits, and put the least significant byte first.
    if (header[elf.EI.CLASS] != elf.ELFCLASS64 or header[elf.EI.DATA] != elf.ELFDATA2LSB) return .other_architecture;
    // A program is one of these two types. An object file or a core dump is not.
    const kind = std.mem.readInt(u16, header[@offsetOf(elf.Elf64_Ehdr, "e_type")..][0..2], .little);
    if (kind != @intFromEnum(elf.ET.EXEC) and kind != @intFromEnum(elf.ET.DYN)) return .not_a_program;
    const machine = std.mem.readInt(u16, header[@offsetOf(elf.Elf64_Ehdr, "e_machine")..][0..2], .little);
    const wanted: elf.EM = switch (architecture) {
        .amd64 => .X86_64,
        .arm64 => .AARCH64,
    };
    return if (machine == @intFromEnum(wanted)) null else .other_architecture;
}

/// The start of an ELF file for tests.
pub fn elf_header(machine: elf.EM) [header_bytes]u8 {
    var header: [header_bytes]u8 = @splat(0);
    header[0..4].* = elf.MAGIC.*;
    header[elf.EI.CLASS] = elf.ELFCLASS64;
    header[elf.EI.DATA] = elf.ELFDATA2LSB;
    std.mem.writeInt(u16, header[@offsetOf(elf.Elf64_Ehdr, "e_type")..][0..2], @intFromEnum(elf.ET.EXEC), .little);
    std.mem.writeInt(u16, header[@offsetOf(elf.Elf64_Ehdr, "e_machine")..][0..2], @intFromEnum(machine), .little);
    return header;
}

test "a program for each architecture" {
    const expect = std.testing.expectEqual;
    try expect(null, check(&elf_header(.X86_64), .amd64));
    try expect(null, check(&elf_header(.AARCH64), .arm64));
    try expect(Problem.script, check("#!/bin/sh\n", .arm64).?);
    try expect(Problem.other_architecture, check(&elf_header(.AARCH64), .amd64).?);
    try expect(Problem.other_architecture, check(&elf_header(.X86_64), .arm64).?);
    try expect(Problem.not_a_program, check(elf_header(.X86_64)[0 .. header_bytes - 1], .amd64).?);
    // A program of macOS.
    try expect(Problem.not_a_program, check("\xcf\xfa\xed\xfe" ++ "\x00" ** 16, .arm64).?);
    try expect(Problem.not_a_program, check("", .amd64).?);
    var object = elf_header(.X86_64);
    object[@offsetOf(elf.Elf64_Ehdr, "e_type")] = @intFromEnum(elf.ET.REL);
    try expect(Problem.not_a_program, check(&object, .amd64).?);
    var narrow = elf_header(.X86_64);
    narrow[elf.EI.CLASS] = elf.ELFCLASS32;
    try expect(Problem.other_architecture, check(&narrow, .amd64).?);
    var big_endian = elf_header(.AARCH64);
    big_endian[elf.EI.DATA] = elf.ELFDATA2MSB;
    try expect(Problem.other_architecture, check(&big_endian, .arm64).?);
}
