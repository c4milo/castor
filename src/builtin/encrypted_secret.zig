//! `encrypted_secret`: one encrypted value of a file of secrets. A file gets a handle in place of the value, and the list
//! keeps only where the value is. So neither a file nor a function that writes the output can read it.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../limits.zig");
const Mistake = @import("../mistake.zig").Mistake;
const Scope = @import("../image_scope.zig").Scope;

const Allocator = std.mem.Allocator;
const Error = alondra.Error;
const Rule = dique.Rule;

pub const function = "encrypted_secret";

/// The type of what `encrypted_secret` returns, for annotations and messages.
pub const Secret = opaque {
    /// A text with `<Secret>` in it would reach the provider in place of the real one.
    pub const is_formattable = false;
};

/// How to repair a plain text in the place of a `Secret`.
pub const plain_text_help = "Put the value in an encrypted file, and give " ++ function ++ "(...)";

/// Whether a message says that a value has another type than `Secret`, as in `got str, want Secret | None`.
pub fn is_wanted(parts: alondra.MessageParts) bool {
    const mismatch = parts.mismatch orelse return false;
    var words = std.mem.tokenizeAny(u8, mismatch.want, " |[](),");
    while (words.next()) |word| {
        if (std.mem.eql(u8, word, "Secret")) return true;
    }
    return false;
}

/// Where the value is. These are also the arguments of `encrypted_secret`.
pub const SecretReference = struct {
    /// The path from the folder of the first Starlark file.
    file: []const u8,
    /// The names that lead to the value in the JSON, one for each level.
    names: []const []const u8,

    pub const rules = .{
        .file = Rule{ .text = .{ .characters_max = limits.secret_path_characters_max } },
        .names = Rule{ .text = .{ .characters_max = limits.secret_key_characters_max } },
    };
};

/// Checks the references. The library does no I/O, so its host reads the files.
pub const SecretReader = struct {
    context: ?*anyopaque,
    /// Returns null when the file has an encrypted text at the names. This needs no key.
    check: *const fn (context: ?*anyopaque, reference: SecretReference) ?Refusal,

    /// The text stays valid as long as the host's memory does.
    pub const Refusal = struct {
        parameter: enum { file, names },
        reason: []const u8,
        help: ?[]const u8 = null,
    };
};

/// What the files gave to `encrypted_secret`. The index of a handle is a position in the list.
pub const SecretList = struct {
    references: std.ArrayList(SecretReference),
    reader: ?SecretReader = null,
    /// What the check that failed knows about the mistake.
    mistake: Mistake = .{},

    pub fn init(gpa: Allocator) Allocator.Error!SecretList {
        return .{ .references = try .initCapacity(gpa, limits.secrets_max) };
    }

    pub fn deinit(secrets: *SecretList, gpa: Allocator) void {
        secrets.references.deinit(gpa);
        secrets.* = undefined;
    }

    /// Forgets the references, and keeps the memory.
    pub fn clear(secrets: *SecretList) void {
        secrets.references.clearRetainingCapacity();
        secrets.mistake = .{};
    }

    pub fn get(secrets: *const SecretList, handle: alondra.Handle(Secret)) SecretReference {
        return secrets.references.items[handle.index];
    }

    /// Gives the files the function and its type. The list must not move after this.
    pub fn define(secrets: *SecretList, evaluator: *alondra.Evaluator) Error!void {
        try evaluator.define_type(alondra.Handle(Secret));
        try evaluator.define_function(function, secrets, declare);
    }

    fn declare(secrets: *SecretList, evaluator: *alondra.Evaluator, reference: SecretReference) Error!alondra.Handle(Secret) {
        const scope: Scope = .{ .evaluator = evaluator, .function = function, .mistake = &secrets.mistake };
        try dique.check_count(scope, "names", reference.names.len, limits.secret_key_names_max);
        try dique.check(scope, reference);
        if (reference.names.len == 0) return scope.refuse("names", "write the names that lead to the value, such as [\"database\", \"password\"]", .{});
        const reader = secrets.reader orelse return scope.fail("this program cannot read a file of secrets", .{});
        if (reader.check(reader.context, reference)) |refusal| {
            if (refusal.help) |help| secrets.mistake.help.print("{s}", .{help});
            return scope.refuse(@tagName(refusal.parameter), "{s}", .{refusal.reason});
        }
        const index: u32 = @intCast(secrets.references.items.len);
        secrets.references.appendBounded(reference) catch return scope.fail("the files name more than {d} secrets", .{limits.secrets_max});
        return .{ .index = index };
    }
};
