//! The part of the program that reads the values for `main` from a JSON file, for the option `--arguments`.
const std = @import("std");
const alondra = @import("alondra");
const castor = @import("castor");
const source_files = @import("io").source_files;

const Allocator = std.mem.Allocator;
const Evaluator = alondra.Evaluator;
const Io = std.Io;
const Json = std.json.Value;
const Value = alondra.Value;

/// The path that stands for the standard input.
pub const standard_input = "-";

pub const Arguments = alondra.Dict([]const u8, Value);

pub const ArgumentsFile = struct {
    /// Keeps the text and the JSON until the program ends.
    arena: Allocator,
    evaluator: *Evaluator,
    /// Why castor cannot use the file, after `error.Refused`.
    reason: []const u8 = "",
    /// What `read` read. A second run takes it, because nothing can read the standard input twice.
    text: ?[]const u8 = null,

    /// Reads the members of the JSON object in the file, as arguments with these names.
    pub fn read(file: *ArgumentsFile, io: Io, path: []const u8) error{ Refused, OutOfMemory }!Arguments {
        if (file.text == null) file.text = read_text(file.arena, io, path) catch |err| return file.refuse(err);
        return file.parse(file.text.?);
    }

    fn parse(file: *ArgumentsFile, text: []const u8) error{ Refused, OutOfMemory }!Arguments {
        var scanner: std.json.Scanner = .initCompleteInput(file.arena, text);
        var diagnostics: std.json.Diagnostics = .{};
        scanner.enableDiagnostics(&diagnostics);
        const json = std.json.parseFromTokenSourceLeaky(Json, file.arena, &scanner, .{ .duplicate_field_behavior = .@"error" }) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            // The message does not show the text, because it can have a secret.
            const problem = if (err == error.DuplicateField) "an object has two members with the same name" else "it is not correct JSON";
            file.reason = try std.fmt.allocPrint(file.arena, "{s}, at line {d}, column {d}", .{ problem, diagnostics.getLine(), diagnostics.getColumn() });
            return error.Refused;
        };
        if (json != .object) return file.refuse(error.NotJsonObject);
        const entries = try file.arena.alloc(Arguments.Entry, json.object.count());
        for (entries, json.object.keys(), json.object.values()) |*entry, name, member| {
            const value = to_value(file.evaluator, member, 1) catch |err| {
                file.reason = try std.fmt.allocPrint(file.arena, "for the member {f}: {s}", .{ castor.VisibleText{ .text = name }, source_files.reason(err) });
                return error.Refused;
            };
            entry.* = .{ .key = name, .value = value };
        }
        return .{ .entries = entries };
    }

    fn refuse(file: *ArgumentsFile, err: anyerror) error{Refused} {
        file.reason = source_files.reason(err);
        return error.Refused;
    }
};

fn read_text(arena: Allocator, io: Io, path: []const u8) ![]const u8 {
    const limit: Io.Limit = .limited(castor.limits.source_bytes_max + 1);
    if (!std.mem.eql(u8, path, standard_input)) return Io.Dir.cwd().readFileAlloc(io, path, arena, limit);
    var buffer: [4096]u8 = undefined;
    var stdin = Io.File.stdin().readerStreaming(io, &buffer);
    return stdin.interface.allocRemaining(arena, limit) catch |err| if (err == error.ReadFailed) stdin.err.? else err;
}

/// An object gives a dict, and an array gives a list.
fn to_value(evaluator: *Evaluator, json: Json, depth: usize) !Value {
    if (depth > castor.limits.arguments_depth_max) return error.NestedTooDeep;
    const heap = &evaluator.heap;
    switch (json) {
        .null => return .none,
        .bool => |is_true| return .from_bool(is_true),
        .integer => |number| return alondra.integer.from_i64(heap, number),
        .float => |number| return heap.new_float(number),
        // The parser gives the text of a number that fits in neither of the two.
        .number_string => return error.NumberTooLarge,
        .string => |text| return .from_object(try heap.new_string(text)),
        .array => |items| {
            const list = try alondra.list.create_with_capacity(heap, items.items.len);
            for (items.items) |item| try alondra.list.append(heap, list, try to_value(evaluator, item, depth + 1));
            return .from_object(list);
        },
        .object => |members| {
            const dict = try heap.create(alondra.object.Dict, 0, .{});
            for (members.keys(), members.values()) |name, member| {
                try alondra.keys.put(evaluator, &dict.table, .from_object(try heap.new_string(name)), try to_value(evaluator, member, depth + 1));
            }
            return .from_object(dict);
        },
    }
}

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    evaluator: Evaluator,

    fn init(fixture: *Fixture) !void {
        fixture.arena = .init(std.testing.allocator);
        try fixture.evaluator.init(std.testing.allocator, .{ .heap_bytes = 1 << 20 });
    }

    fn deinit(fixture: *Fixture) void {
        fixture.evaluator.deinit(std.testing.allocator);
        fixture.arena.deinit();
    }
};

test "a value of JSON gives one of Starlark" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var file: ArgumentsFile = .{ .arena = fixture.arena.allocator(), .evaluator = &fixture.evaluator };
    const arguments = try file.parse(
        \\{"none": null, "yes": true, "count": -9223372036854775808, "ratio": 1.5, "name": "a\u00e9", "zones": ["a", {"b": [1]}], "empty": {}}
    );
    const expected = [_][2][]const u8{
        .{ "none", "None" },
        .{ "yes", "True" },
        .{ "count", "-9223372036854775808" },
        .{ "ratio", "1.5" },
        .{ "name", "\"aé\"" },
        .{ "zones", "[\"a\", {\"b\": [1]}]" },
        .{ "empty", "{}" },
    };
    for (expected, arguments.entries) |pair, entry| {
        try std.testing.expectEqualStrings(pair[0], entry.key);
        try std.testing.expectEqualStrings(pair[1], try fixture.evaluator.representation_of(entry.value));
    }
}

test "JSON that castor cannot use" {
    const depth_max = castor.limits.arguments_depth_max;
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "", "it is not correct JSON, at line 1, column 1" },
        .{ "{\n  \"a\": 1,\n}", "it is not correct JSON, at line 3, column 1" },
        .{ "{} {}", "it is not correct JSON, at line 1, column 4" },
        .{ "{\"a\": 1, \"a\": 2}", "an object has two members with the same name, at line 1, column 16" },
        .{ "[1]", "it must be one JSON object, with a member for each argument" },
        .{ "{\"a\": 9223372036854775808}", "for the member a: a number is too large" },
        .{ "{\"a\": 1e999}", "for the member a: a number is too large" },
        .{ "{\"a\": " ++ "[" ** (depth_max + 1) ++ "]" ** (depth_max + 1) ++ "}", std.fmt.comptimePrint("for the member a: it nests more than {d} deep", .{depth_max}) },
    }) |case| {
        const text, const expected = case;
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        var file: ArgumentsFile = .{ .arena = fixture.arena.allocator(), .evaluator = &fixture.evaluator };
        try std.testing.expectError(error.Refused, file.parse(text));
        try std.testing.expectEqualStrings(expected, file.reason);
    }
}
