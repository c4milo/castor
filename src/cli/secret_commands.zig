//! `castor secrets`: makes a key, and changes the encrypted files that `encrypted_secret` reads. No command prints a decrypted value.
const std = @import("std");
const castor = @import("castor");
const secret_file = @import("secret_file");
const stdx = @import("stdx");
const KeyFile = @import("secret_keys.zig").KeyFile;
const secret_input = @import("secret_input.zig");
const SecretEditor = @import("secret_editor.zig").SecretEditor;
const secret_store = @import("secret_store.zig");

const Allocator = std.mem.Allocator;
const Environment = std.process.Environ.Map;
const Io = std.Io;
const Json = std.json.Value;
const Members = secret_file.Members;
const Opened = secret_store.Opened;
const SecretStore = secret_store.SecretStore;
const VisibleText = castor.VisibleText;

pub const usage =
    \\castor secrets writes the encrypted files that encrypted_secret reads. They are JSON files in which
    \\only the values are encrypted.
    \\
    \\Usage:
    \\  castor secrets keygen [--rotate]        Make your key. With --rotate, put a new key before the one you have
    \\  castor secrets edit <file>              Open the decrypted file in your editor, and encrypt it again
    \\  castor secrets set <file> <name>...     Ask for a value, or read it from the standard input, and encrypt it
    \\                                          at these names
    \\  castor secrets reencrypt <file>         Encrypt each value again with the first of your keys
    \\  castor secrets help                     Print this text
    \\
    \\edit and set make the file when it does not exist. Each person who reads the file needs the same key. Give it to
    \\them in a private way, such as a password manager, and never put it into the repository.
    \\
    \\castor reads the key from CASTOR_SECRETS_KEY. Without it, castor reads the file in CASTOR_SECRETS_KEY_FILE, or
    \\castor/secrets.key in XDG_CONFIG_HOME or ~/.config. edit starts the editor in EDITOR.
    \\
;

const Error = error{ Usage, Refused, OutOfMemory };

pub const SecretCommands = struct {
    io: Io,
    arena: Allocator,
    environment: *const Environment,
    crypto: *const stdx.crypto.Context,

    /// Runs the command in `arguments`, and returns the status of the program.
    pub fn run(commands: SecretCommands, arguments: []const []const u8) error{OutOfMemory}!u8 {
        commands.run_command(arguments) catch |err| switch (err) {
            error.Usage => {
                std.debug.print("\n{s}", .{usage});
                return 2;
            },
            error.Refused => return 1,
            error.OutOfMemory => return error.OutOfMemory,
        };
        return 0;
    }

    fn run_command(commands: SecretCommands, arguments: []const []const u8) Error!void {
        if (arguments.len == 0) return refuse_usage("secrets needs a command", "");
        if (std.mem.eql(u8, arguments[0], "keygen")) return commands.run_keygen(arguments[1..]);
        const Command = enum { edit, set, reencrypt };
        const command = std.meta.stringToEnum(Command, arguments[0]) orelse return refuse_usage("Unknown command: secrets ", arguments[0]);
        const rest = arguments[1..];
        if (rest.len == 0) return refuse_usage(arguments[0], " needs a file");
        if (std.mem.startsWith(u8, rest[0], "-")) return refuse_usage("Unknown option: ", rest[0]);
        if (command != .set and rest.len > 1) return refuse_usage("Unexpected argument: ", rest[1]);
        const store: SecretStore = .{ .io = commands.io, .arena = commands.arena, .crypto = commands.crypto, .key_file = commands.key_file(), .path = rest[0] };
        switch (command) {
            .edit => return commands.edit(store),
            .set => return if (rest.len > 1) commands.set(store, rest[1..]) else refuse_usage("set needs the names that lead to the value", ""),
            .reencrypt => return reencrypt(store),
        }
    }

    fn key_file(commands: SecretCommands) KeyFile {
        return .{ .io = commands.io, .arena = commands.arena, .environment = commands.environment };
    }

    fn run_keygen(commands: SecretCommands, options: []const []const u8) Error!void {
        const is_rotation = options.len > 0 and std.mem.eql(u8, options[0], "--rotate");
        const rest = if (is_rotation) options[1..] else options;
        if (rest.len > 0) return refuse_usage("Unexpected argument: ", rest[0]);
        const file = commands.key_file();
        if (file.has_variable()) {
            std.debug.print("castor: CASTOR_SECRETS_KEY has your key, and castor would not read a file with a new one. Unset the variable first\n", .{});
            return error.Refused;
        }
        const path = file.path() catch |err| return secret_store.refuse_file("use", "the file of your keys", err);
        return if (is_rotation) commands.rotate(file, path) else commands.keygen(file, path);
    }

    /// A second run changes nothing, so a script can always start with this command.
    fn keygen(commands: SecretCommands, file: KeyFile, path: []const u8) Error!void {
        _ = file.read_file() catch |err| {
            if (err != error.FileNotFound) return secret_store.refuse_file("use", path, err);
            file.create(commands.crypto) catch |other| return secret_store.refuse_file("write", path, other);
            std.debug.print("castor: made your key in {f}. Keep a copy in a password manager. Without it, nobody can decrypt your files\n", .{VisibleText{ .text = path }});
            return;
        };
        std.debug.print("castor: you have a key already, in {f}\n", .{VisibleText{ .text = path }});
    }

    fn rotate(commands: SecretCommands, file: KeyFile, path: []const u8) Error!void {
        file.rotate(commands.crypto) catch |err| return secret_store.refuse_file("change", path, if (err == error.FileNotFound) error.NoKey else err);
        std.debug.print("castor: put a new key before the old one in {f}. Give the new key to your team first. Then run castor secrets reencrypt for each of your files, and delete the old key\n", .{VisibleText{ .text = path }});
    }

    fn reencrypt(store: SecretStore) Error!void {
        const keys = try store.read_keys();
        const opened = try store.open(keys) orelse return store.refuse("read", error.FileNotFound);
        try store.save(.{ .keys = keys, .values = opened.values, .opened = &opened, .encrypts_all = true });
    }

    fn set(commands: SecretCommands, store: SecretStore, names: []const []const u8) Error!void {
        try check_names(names);
        const keys = try store.read_keys();
        const opened = try store.open(keys);
        const value = try commands.read_value();
        const values = put(commands.arena, if (opened) |old| old.values else .empty, names, value) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.HasNames, error.IsValue => {
                const path = try std.mem.join(commands.arena, ".", names);
                const problem = if (err == error.HasNames) "other names are below it. Add the names that lead to one value" else "a name on the way has a value, so no name can be below it";
                std.debug.print("castor: cannot write a value at {f}: {s}\n", .{ VisibleText{ .text = path }, problem });
                return error.Refused;
            },
        };
        secret_file.check(values) catch |err| return store.refuse("write", err);
        try store.save(.{ .keys = keys, .values = values, .opened = if (opened) |*old| old else null });
    }

    fn read_value(commands: SecretCommands) error{ Refused, OutOfMemory }![]const u8 {
        const value = secret_input.read(commands.io, commands.arena) catch |err| return secret_store.refuse_file("read", "the standard input", err);
        const problem = if (value.len == 0) "the value is empty" else if (!std.unicode.utf8ValidateSlice(value)) "the value is not UTF-8" else return value;
        std.debug.print("castor: {s}\n", .{problem});
        return error.Refused;
    }

    fn edit(commands: SecretCommands, store: SecretStore) Error!void {
        const keys = try store.read_keys();
        const opened = try store.open(keys);
        const before = try secret_file.to_text(commands.arena, if (opened) |old| old.values else .empty);
        var editor = SecretEditor.init(commands.io, commands.arena, commands.environment, std.fs.path.basename(store.path)) catch |err| return store.refuse("edit", err);
        // Only after castor wrote the file, so that a person can correct the text when castor refuses it.
        defer editor.deinit();
        editor.write(before) catch |err| return store.refuse("edit", err);
        const earlier: ?*const Opened = if (opened) |*old| old else null;
        while (true) {
            return commands.edit_once(store, &editor, keys, earlier, before) catch |err| {
                if (err == error.OutOfMemory or !try commands.wants_to_continue(store, earlier)) return err;
                continue;
            };
        }
    }

    fn edit_once(commands: SecretCommands, store: SecretStore, editor: *const SecretEditor, keys: []const secret_file.Key, opened: ?*const Opened, before: []const u8) error{ Refused, OutOfMemory }!void {
        const text = editor.edit() catch |err| return store.refuse("edit", err);
        if (!std.mem.eql(u8, text, before)) return store.save(.{ .keys = keys, .values = try commands.parse(text), .opened = opened });
        const path: VisibleText = .{ .text = store.path };
        if (opened == null) {
            std.debug.print("castor: you wrote no value, so castor did not make {f}\n", .{path});
        } else {
            std.debug.print("castor: {f} did not change. If your editor is still open, set EDITOR to a command that waits, such as \"code --wait\"\n", .{path});
        }
    }

    /// A message says what is wrong, but does not have the text, because it has secrets.
    fn parse(commands: SecretCommands, text: []const u8) error{ Refused, OutOfMemory }!Members {
        return secret_file.parse(commands.arena, text) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            std.debug.print("castor: cannot encrypt the text: {s}", .{secret_store.reason(err)});
            if (err == error.NotJson) if (find_mistake(commands.arena, text)) |place| std.debug.print(", at line {d}, column {d}", .{ place.line, place.column });
            std.debug.print("\n", .{});
            return error.Refused;
        };
    }

    /// Without a terminal, nobody can answer.
    fn wants_to_continue(commands: SecretCommands, store: SecretStore, opened: ?*const Opened) error{OutOfMemory}!bool {
        // castor can no longer write this text, but the person can still copy the change.
        if (!try store.is_same(opened)) std.debug.print("castor: copy your change out of the editor. Then quit, and run castor secrets edit again\n", .{});
        const stdin = Io.File.stdin();
        if (!(stdin.isTty(commands.io) catch false)) return false;
        std.debug.print("Press Enter to open the editor again, or type q to discard the change: ", .{});
        var buffer: [256]u8 = undefined;
        var reader = stdin.readerStreaming(commands.io, &buffer);
        const line = reader.interface.takeDelimiterExclusive('\n') catch return false;
        return line.len == 0;
    }
};

fn check_names(names: []const []const u8) error{Usage}!void {
    for (names) |name| {
        // The JSON would not be correct, and then nobody could read the other secrets in the file.
        if (name.len == 0 or !std.unicode.utf8ValidateSlice(name)) return refuse_usage("a name is empty, or it is not UTF-8", "");
    }
}

fn refuse_usage(first: []const u8, second: []const u8) error{Usage} {
    std.debug.print("castor: {s}{f}\n", .{ first, VisibleText{ .text = second } });
    return error.Usage;
}

/// Returns the values with a text at the names. It makes the objects on the way that do not exist.
fn put(arena: Allocator, values: Members, names: []const []const u8, text: []const u8) error{ HasNames, IsValue, OutOfMemory }!Members {
    // The old values stay as they are, because the encryption compares the new ones with them.
    var changed = try values.clone(arena);
    const member = changed.get(names[0]);
    if (names.len == 1) {
        if (member != null and member.? == .object) return error.HasNames;
        try changed.put(arena, names[0], .{ .string = text });
        return changed;
    }
    if (member != null and member.? != .object) return error.IsValue;
    const inner: Members = if (member) |json| json.object else .empty;
    try changed.put(arena, names[0], .{ .object = try put(arena, inner, names[1..], text) });
    return changed;
}

const Place = struct { line: u64, column: u64 };

fn find_mistake(arena: Allocator, text: []const u8) ?Place {
    var scanner: std.json.Scanner = .initCompleteInput(arena, text);
    var diagnostics: std.json.Diagnostics = .{};
    scanner.enableDiagnostics(&diagnostics);
    _ = std.json.parseFromTokenSourceLeaky(Json, arena, &scanner, .{}) catch return .{ .line = diagnostics.getLine(), .column = diagnostics.getColumn() };
    return null;
}

test "castor puts a value beside the old ones" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const values = try secret_file.parse(arena, "{\"a\": {\"b\": \"1\"}}");
    const changed = try put(arena, values, &.{ "a", "c", "d" }, "2");
    try std.testing.expectEqualStrings("{\"a\":{\"b\":\"1\",\"c\":{\"d\":\"2\"}}}", try std.json.Stringify.valueAlloc(arena, Json{ .object = changed }, .{}));
    try std.testing.expectEqual(1, values.get("a").?.object.count());
    try std.testing.expectError(error.HasNames, put(arena, values, &.{"a"}, "2"));
    try std.testing.expectError(error.IsValue, put(arena, values, &.{ "a", "b", "c" }, "2"));
}
