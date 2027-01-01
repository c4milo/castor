//! The function `mask(text)`, which keeps a text out of everything that castor prints. A file gets a handle in place of the
//! text, so neither the file nor a function that writes the output can read it.
const std = @import("std");
const alondra = @import("alondra");
const limits = @import("../limits.zig");

const Allocator = std.mem.Allocator;
const Arguments = alondra.Arguments;
const Builtin = alondra.object.Builtin;
const Error = alondra.Error;
const Evaluator = alondra.Evaluator;
const MaskedHandle = alondra.Handle(Masked);
const Signature = std.meta.Child(std.meta.Child(@FieldType(Builtin, "signature")));

/// The type of what `mask` returns, for annotations and messages.
pub const Masked = opaque {
    /// A text with `<Masked>` in it would reach the provider in place of the real one.
    pub const is_formattable = false;
};

/// The value of an argument that takes a string or the result of `mask`.
pub const MaskableText = union(enum) { plain: []const u8, masked: MaskedHandle };

/// The real texts. The index of a handle is a position in the list.
pub const MaskedTexts = struct {
    texts: std.ArrayList([]const u8),

    pub fn init(gpa: Allocator) Allocator.Error!MaskedTexts {
        return .{ .texts = try .initCapacity(gpa, limits.masked_texts_max) };
    }

    pub fn deinit(masked: *MaskedTexts, gpa: Allocator) void {
        masked.texts.deinit(gpa);
        masked.* = undefined;
    }

    /// The real text, for a provider or a check. Never print it.
    pub fn text_of(masked: *const MaskedTexts, value: MaskableText) []const u8 {
        return switch (value) {
            .plain => |text| text,
            .masked => |handle| masked.texts.items[handle.index],
        };
    }

    /// Gives the files `mask`. The list must not move after this.
    pub fn define(masked: *MaskedTexts, evaluator: *Evaluator) Error!void {
        try evaluator.define_type(MaskedHandle);
        // `define_function` makes functions whose arguments need a name, and `mask` takes its one argument without it.
        const function = try evaluator.heap.create(Builtin, 0, .init("mask", mask));
        function.signature = &signature;
        function.context = masked;
        try evaluator.define("mask", .from_object(function));
    }

    const signature: Signature = .{
        .parameters = &.{.{ .name = "text", .type = .string }},
        .result = .{ .handle = &MaskedHandle.handle_type },
    };

    fn mask(evaluator: *Evaluator, arguments: *const Arguments) Error!alondra.Value {
        const masked: *MaskedTexts = @ptrCast(@alignCast(arguments.function.context.?));
        const value = (try arguments.bind(evaluator, &.{"text"}))[0];
        const text = value.text() orelse return evaluator.fail_argument("mask", &.{.{ .name = "text" }}, "got {s}, want str", .{value.type_name()});
        const index: u32 = @intCast(masked.texts.items.len);
        // Equal texts get different handles, so that a file cannot compare a masked text with a guess.
        masked.texts.appendBounded(text) catch return evaluator.fail_argument("mask", &.{}, "the files mask more than {d} texts", .{limits.masked_texts_max});
        return .from_object(try evaluator.heap.create(alondra.object.Handle, 0, .{ .index = index, .type = &MaskedHandle.handle_type }));
    }
};
