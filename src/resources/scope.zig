//! What the check of a resource needs: the resources before it, and a way to fail with the words that alondra uses.
const std = @import("std");
const alondra = @import("alondra");
const DependencyList = @import("dependency_list.zig").DependencyList;
const dique = @import("dique");
const keep_file = @import("../image_scope.zig").keep_file;
const limits = @import("../limits.zig");
const MaskableText = @import("../builtin/mask.zig").MaskableText;
const mistake_module = @import("../mistake.zig");
const Mistake = mistake_module.Mistake;
const Path = mistake_module.Path;
const pem_text = @import("../pem_text.zig");
const resource_list = @import("resource_list.zig");

/// What tells the resources of one type apart, for castor and at the provider.
pub const Key = struct {
    fields: []const []const u8,
    /// Whether `Web` and `web` are the same name.
    ignores_case: bool = false,
    /// Whether two places of the provider, such as two accounts or two regions of AWS, cannot have the same one either.
    is_global: bool = false,
};

pub const Tags = alondra.Dict([]const u8, []const u8);
pub const no_tags: Tags = .{ .entries = &.{} };

/// How many of these optional fields have a value.
pub fn count_given(declared: anytype, comptime fields: anytype) usize {
    var count: usize = 0;
    inline for (fields) |field| count += @intFromBool(@field(declared, field) != null);
    return count;
}

pub const Scope = struct {
    evaluator: *alondra.Evaluator,
    resources: *const resource_list.ResourceList,
    /// Keeps the positions of the resources that this one waits for.
    dependencies: *DependencyList,
    /// Keeps the parts of a mistake. A check can give it a headline, a note and a help before it fails.
    mistake: *Mistake,
    /// The function that the file called.
    function: []const u8,
    /// The element of a list or a dict, or the record in a parameter, that the check looks at, if any.
    element: ?Element = null,
    /// Gets the checks that need an unknown value.
    unchecked: *std.ArrayList(resource_list.Unchecked),

    // The declarations that dique needs.
    pub const Error = alondra.Error;
    pub const list_elements_max = limits.list_elements_max;

    pub const Element = struct {
        /// The element that has this one inside, if any. `at` sets it.
        parent: ?*const Element = null,
        /// The parameter, or the field of the outer element, that has the list or the record.
        list: []const u8,
        /// The key of the list or of the record, when the parameter is a dict of them.
        key: ?[]const u8 = null,
        /// Null for the one record of a parameter.
        index: ?usize = null,

        /// Writes this element without the one that has it inside.
        pub fn format(element: Element, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            try writer.writeAll(element.list);
            if (element.key) |key| try writer.print(".{s}", .{key});
            if (element.index) |index| try writer.print("[{d}]", .{index});
        }

        fn outermost(element: *const Element) *const Element {
            var outer = element;
            while (outer.parent) |parent| outer = parent;
            return outer;
        }

        /// Adds the way to this element, from the outermost one.
        pub fn add_to(element: Element, path: *Path) void {
            if (element.parent) |parent| parent.add_to(path);
            path.add_name(element.list);
            if (element.key) |key| path.add_name(key);
            if (element.index) |index| path.add_index(index);
        }
    };

    pub fn init(resources: *resource_list.ResourceList, evaluator: *alondra.Evaluator, function: []const u8) Scope {
        return .{ .evaluator = evaluator, .resources = resources, .dependencies = &resources.dependencies, .mistake = &resources.mistake, .function = function, .unchecked = &resources.unchecked };
    }

    /// The scope for the check of one element. It points to `scope`, which must stay valid as long.
    pub fn at(scope: *const Scope, element: Element) Scope {
        var inner = scope.*;
        inner.element = element;
        inner.element.?.parent = if (scope.element) |*outer| outer else null;
        return inner;
    }

    /// Makes the resource wait for an earlier one that no argument names, but that AWS or a program on an instance uses.
    pub fn depend_on(scope: Scope, handle: anytype) void {
        scope.dependencies.add(handle.index);
    }

    /// Makes the resource wait for each earlier one of a type whose `field` names `target`.
    pub fn depend_on_all(scope: Scope, comptime Type: type, comptime field: []const u8, target: anytype) void {
        var all = scope.resources.all(Type);
        while (all.next()) |declared| {
            if (@field(declared, field).index == target.index) scope.depend_on(all.handle());
        }
    }

    /// Makes the resource wait for an earlier one that the provider demands, and returns that one. `found` is the optional
    /// handle that the check found. Refuses the parameter when it is null.
    pub fn need(scope: Scope, found: anytype, parameter: []const u8, comptime format: []const u8, arguments: anytype) Error!@typeInfo(@TypeOf(found)).optional.child {
        const handle = found orelse return scope.refuse(parameter, format, arguments);
        scope.depend_on(handle);
        return handle;
    }

    /// Fails because of the whole call, or of the whole element.
    pub fn fail(scope: Scope, comptime format: []const u8, arguments: anytype) Error {
        return scope.refuse(null, format, arguments);
    }

    /// Fails because of one parameter, or of one field of the element. Null means the element itself.
    pub fn refuse(scope: Scope, parameter: ?[]const u8, comptime format: []const u8, arguments: anytype) Error {
        var path: Path = .{};
        if (scope.element) |element| element.add_to(&path);
        // A check can name a field of a record too, as in `redirect_config.port`.
        var fields = std.mem.splitScalar(u8, parameter orelse "", '.');
        while (fields.next()) |field| if (field.len > 0) path.add_name(field);
        return scope.mistake.fail(scope.evaluator, scope.function, &path, format, arguments);
    }

    /// Refuses a file of this computer that castor cannot read. The reason has no value of the file.
    pub fn refuse_file(scope: Scope, parameter: []const u8, path: []const u8, reason: []const u8) Error {
        keep_file(scope.mistake, path, reason);
        return scope.refuse(parameter, "{s}: {s}", .{ path, reason });
    }

    /// Refuses the text of a PEM file. dique calls it before each rule.
    pub fn check_every_text(scope: Scope, name: ?[]const u8, text: []const u8, comptime description: ?[]const u8) Error!void {
        return pem_text.refuse(scope, name, text, description);
    }

    /// Fails as `refuse` does. The headline says it in one sentence that names the parameter.
    pub fn refuse_with_headline(scope: Scope, parameter: []const u8, headline: []const u8, comptime format: []const u8, arguments: anytype) Error {
        scope.mistake.headline.print("{s}", .{headline});
        return scope.refuse(parameter, format, arguments);
    }

    /// Fails as `fail` does. The help says how to repair the mistake.
    pub fn fail_with_help(scope: Scope, help: []const u8, comptime format: []const u8, arguments: anytype) Error {
        scope.mistake.help.print("{s}", .{help});
        return scope.fail(format, arguments);
    }

    /// Fails because an earlier element of the list is equal to this one.
    pub fn fail_as_repeated(scope: Scope) Error {
        scope.mistake.headline.print("The list has this value twice", .{});
        return scope.fail("the list has it already", .{});
    }

    /// The real text of a parameter that takes a string or the result of `mask`. Null as `parameter` means the element
    /// itself. A message must not have the text in it.
    pub fn check_maskable(scope: Scope, parameter: ?[]const u8, value: MaskableText) Error![]const u8 {
        const text = scope.resources.masked_texts.text_of(value);
        // `str` and `repr` write these for a value that castor hides, and the provider would get them in place of the real text.
        // `<Secret>` is also a name that people use in XML.
        const has_secrets = scope.resources.secrets.references.items.len > 0;
        if (has_secrets and std.mem.find(u8, text, "<Secret>") != null) return scope.refuse(parameter, "the text has <Secret> in place of an encrypted value", .{});
        if (std.mem.find(u8, text, "<Masked>") == null) return text;
        scope.mistake.help.print("Make the whole text first, and then mask it, as in mask(\"TOKEN=\" + token)", .{});
        return scope.refuse(parameter, "the text has <Masked> in place of a masked value", .{});
    }

    /// Records that castor cannot check `parameter`, because it does not know `needs` of the data source. When the scope has an
    /// element, the parameter is the outermost list, and `parameter` has no effect.
    pub fn leave_unchecked(scope: Scope, parameter: ?[]const u8, data_source: u32, needs: []const u8, reason: resource_list.Unchecked.Reason) Error!void {
        return scope.add_unchecked(.{
            // The list gets the resource after its check.
            .resource = @intCast(scope.resources.entries.items.len),
            .parameter = if (scope.element) |*element| element.outermost().list else parameter.?,
            .data_source = data_source,
            .needs = needs,
            .reason = reason,
        });
    }

    /// Records a check that castor cannot do, once.
    pub fn add_unchecked(scope: Scope, unchecked: resource_list.Unchecked) Error!void {
        const list = scope.unchecked;
        for (list.items) |other| {
            if (other.resource == unchecked.resource and other.data_source == unchecked.data_source and std.mem.eql(u8, other.parameter, unchecked.parameter) and std.mem.eql(u8, other.needs, unchecked.needs)) return;
        }
        list.appendBounded(unchecked) catch return scope.fail("the files have more than {d} checks that castor cannot do", .{limits.unchecked_max});
    }

    /// Refuses a list with the same resource or the same text twice.
    pub fn check_unique(scope: Scope, list: []const u8, items: anytype) Error!void {
        for (items, 0..) |item, index| {
            for (items[0..index]) |earlier| {
                if (resource_list.is_equal(item, earlier, false)) return scope.at(.{ .list = list, .index = index }).fail_as_repeated();
            }
        }
    }
};
