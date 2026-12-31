//! The rules of this project that a linter can check. The rules are pepegrillo's, and this file holds their
//! configuration. `zig build lint` runs them.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const provider_imports = @import("provider_imports.zig");
const lint = pepegrillo.lint;
const rules = lint.rules;

const library: lint.Scope = .{
    .extensions = &.{".zig"},
    .include_directories = &.{"src"},
    // The program reads, formats and runs the files, reads the command line, writes the images, and sends the requests.
    .exclude_directories = &.{ "src/cli", "src/io" },
    .exclude_paths = &.{"src/main.zig"},
};

const heap_names = [_][]const u8{"std.heap"};
const io_names = [_][]const u8{ "std.posix", "std.fs", "std.Thread", "std.Io.net", "std.Io.File", "std.Io.Dir", "std.process" };
const clock_names = [_][]const u8{ "std.time", "std.Random" };
const cryptography_names = [_][]const u8{"std.crypto"};

// A name that Zig moved would make its entry check nothing, so the build stops here.
comptime {
    lint.assert_all_resolve(std, "std", &(heap_names ++ io_names ++ clock_names ++ cryptography_names));
}

const heap = rules.forbidden_references.Rule(.{
    .name = "heap",
    .scope = library,
    .prefixes = &heap_names,
    .reason = "the program gives `init` its allocator",
});

const io = rules.forbidden_references.Rule(.{
    .name = "io",
    .scope = library,
    .prefixes = &io_names,
    .reason = "the library does no I/O and starts no thread",
});

const determinism = rules.forbidden_references.Rule(.{
    .name = "determinism",
    .scope = library,
    .prefixes = &clock_names,
    .reason = "the same files always give the same resources",
});

// Unlike `library`, it has the program too. The boot programs run in the firmware, where stdx.crypto does not build.
const cryptography_scope: lint.Scope = .{
    .extensions = &.{".zig"},
    .include_directories = &.{"src"},
    .exclude_directories = &.{"src/io/boot_programs"},
};

const cryptography = rules.forbidden_references.Rule(.{
    .name = "cryptography",
    .scope = cryptography_scope,
    .prefixes = &cryptography_names,
    // It only clears memory.
    .exceptions = &.{.{ .prefix = "std.crypto", .last_segment_prefixes = &.{"secureZero"} }},
    .reason = "castor takes its cryptography from stdx.crypto",
});

// The names in stdx.crypto of the signatures and keys that a quantum computer can break.
const classical_keys = rules.forbidden_references.Rule(.{
    .name = "classical-keys",
    .scope = .{
        .extensions = cryptography_scope.extensions,
        .include_directories = cryptography_scope.include_directories,
        .exclude_directories = cryptography_scope.exclude_directories,
        // Signs an ISO image for Secure Boot. The firmware of today checks RSA.
        .exclude_paths = &.{"src/boot/PrivateKey.zig"},
    },
    .segment_names = &.{ "jws", "certificate_request", "RsaKey", "EcdsaP256Key" },
    .reason = "castor uses only post-quantum keys",
});

const unbounded_loop = rules.unbounded_loop.Rule(.{
    .scope = library,
    .forever = .unless_bounded_break,
    .length_read = false,
    .bound = .{ .segments = &.{"limits"}, .last_segment_suffixes = &.{"_max"} },
    .length_reader_names = &.{},
    .messages = .{
        .forever_without_break = "while (true) has no break, so nothing ends the loop",
        .forever_without_bound = "while (true) breaks on no named limit",
        .length_read = "",
    },
});

// A tool writes each types.zig and each outputs.zig whole.
const file_length = rules.file_length.Rule(.{
    .scope = .{ .extensions = &.{".zig"}, .include_directories = &.{ "build", "src", "test", "tools" }, .exclude_basenames = &.{ "types.zig", "outputs.zig" } },
    .lines_max = 500,
    .message_suffix = "; split the file",
});

const markdown = rules.markdown.Rule(.{
    .scope = .{ .extensions = &.{".md"} },
    .pseudo_list_item = true,
    .pseudo_list_letters = .any,
    .pseudo_list_column = .first,
    .fence_language = true,
    .table_columns = true,
    .trailing_whitespace = true,
    .messages = .{
        .pseudo_list_item = "bare \"{[marker]s}\" folds into the paragraph above on GitHub",
        .fence_language = "fenced code block opened with no language",
        .table_columns = "table row holds {[columns]d} columns; its header holds {[header_columns]d}",
        .trailing_whitespace = "trailing whitespace",
    },
});

/// A name uses the term that programmers already know. The rule holds the made-up words to refuse.
const standard_terms = rules.standard_terms.Rule(.{ .scope = .{ .extensions = &.{".zig"} } });

pub fn main(init: std.process.Init) !void {
    return lint.Linter(.{ heap, io, determinism, cryptography, classical_keys, unbounded_loop, file_length, markdown, standard_terms, provider_imports }).main(init);
}
