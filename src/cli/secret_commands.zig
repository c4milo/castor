//! `castor secrets`: makes keys, and changes the encrypted files and their readers. No command prints a decrypted value.
const std = @import("std");
const castor = @import("castor");
const secret_file = @import("secret_file");
const stdx = @import("stdx");
const secret_keys = @import("secret_keys.zig");
const KeyFile = secret_keys.KeyFile;
const secret_input = @import("secret_input.zig");
const SecretEditor = @import("secret_editor.zig").SecretEditor;
const secret_store = @import("secret_store.zig");

const Allocator = std.mem.Allocator;
const Environment = std.process.Environ.Map;
const Io = std.Io;
const Json = std.json.Value;
const Members = secret_file.Members;
const Opened = secret_store.Opened;
const PublicKey = secret_file.PublicKey;
const Reader = secret_file.Reader;
const SecretStore = secret_store.SecretStore;
const readers = secret_file.readers;
const VisibleText = castor.VisibleText;

pub const usage =
    \\castor secrets writes the encrypted files that encrypted_secret reads. They are JSON files in which
    \\only the values are encrypted.
    \\
    \\Usage:
    \\  castor secrets keygen <your name>       Make your private key
    \\  castor secrets keygen --rotate          Put a new private key before the one you have
    \\  castor secrets public-key               Print your public key. A reader of a file needs it to add you
    \\  castor secrets edit <file>              Open the decrypted file in your editor, and encrypt it again
    \\  castor secrets set <file> <name>...     Ask for a value, or read it from the standard input, and encrypt it
    \\                                          at these names
    \\  castor secrets add-reader <file> <public key file>
    \\                                          Let the owner of a public key read and change the file
    \\  castor secrets replace-reader <file> <public key file>
    \\                                          Put a new public key in place of the old one of the same
    \\                                          owner, and encrypt the file again
    \\  castor secrets remove-reader <file> <reader>
    \\                                          Encrypt the file again without this reader
    \\  castor secrets help                     Print this text
    \\
    \\set does not take the value as an argument, because castor does not encrypt a name. edit and set make the file when
    \\it does not exist, and then you are its only reader. Each reader has a private key. Do not give yours to another person, and do not put it into the repository.
    \\
    \\castor reads your private key from CASTOR_SECRETS_KEY. Without it, castor reads the file in
    \\CASTOR_SECRETS_KEY_FILE, or castor/secrets.key in XDG_CONFIG_HOME or ~/.config. edit starts the editor in EDITOR.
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
        // A message or a file would show it.
        for (arguments) |argument| if (std.mem.find(u8, argument, secret_file.PrivateKey.prefix) != null) {
            return refuse_usage("an argument has a private key in it. Put the key into CASTOR_SECRETS_KEY", "");
        };
        const name = arguments[0];
        const rest = arguments[1..];
        if (std.mem.eql(u8, name, "keygen")) return commands.run_keygen(rest);
        if (std.mem.eql(u8, name, "public-key")) return if (rest.len == 0) commands.print_public_key() else refuse_usage("Unexpected argument: ", rest[0]);
        const command = std.meta.stringToEnum(FileCommand, name) orelse return refuse_usage("Unknown command: secrets ", name);
        if (rest.len == 0) return refuse_usage(name, " needs a file");
        if (std.mem.startsWith(u8, rest[0], "-")) return refuse_usage("Unknown option: ", rest[0]);
        return commands.run_file_command(command, rest[0], rest[1..]);
    }

    const FileCommand = enum { edit, set, @"add-reader", @"replace-reader", @"remove-reader" };

    fn run_file_command(commands: SecretCommands, command: FileCommand, path: []const u8, rest: []const []const u8) Error!void {
        const missing = switch (command) {
            .edit => "",
            .set => " needs the names that lead to the value",
            .@"add-reader", .@"replace-reader" => " needs the file of a public key",
            .@"remove-reader" => " needs the name of a reader",
        };
        if (rest.len == 0 and command != .edit) return refuse_usage(@tagName(command), missing);
        const used: usize = if (command == .edit) 0 else 1;
        if (command != .set and rest.len > used) return refuse_usage("Unexpected argument: ", rest[used]);
        if (command == .set) try check_names(rest);
        const store: SecretStore = .{ .io = commands.io, .arena = commands.arena, .crypto = commands.crypto, .keys = try commands.read_keys(), .path = path };
        return switch (command) {
            .edit => commands.edit(store),
            .set => commands.set(store, rest),
            .@"add-reader" => commands.add_reader(store, rest[0]),
            .@"replace-reader" => commands.replace_reader(store, rest[0]),
            .@"remove-reader" => commands.remove_reader(store, rest[0]),
        };
    }

    fn key_file(commands: SecretCommands) KeyFile {
        return .{ .io = commands.io, .arena = commands.arena, .environment = commands.environment };
    }

    fn read_keys(commands: SecretCommands) Error![]const secret_file.PrivateKey {
        const file = commands.key_file();
        return file.read() catch |err| {
            if (file.has_variable()) return secret_store.refuse_file("read", secret_keys.key_variable, if (err == error.EmptyKeyFile) error.EmptyKeyVariable else err);
            const path = file.path() catch "the file of your keys";
            return secret_store.refuse_file("read", path, err);
        };
    }

    fn run_keygen(commands: SecretCommands, arguments: []const []const u8) Error!void {
        if (arguments.len == 0) return refuse_usage("keygen needs your name, such as ana", "");
        if (arguments.len > 1) return refuse_usage("Unexpected argument: ", arguments[1]);
        const is_rotation = std.mem.eql(u8, arguments[0], "--rotate");
        if (!is_rotation and !secret_file.keys.is_name(arguments[0])) return refuse_usage("keygen cannot use this name. ", secret_store.name_rule);
        const file = commands.key_file();
        if (file.has_variable()) {
            std.debug.print("castor: CASTOR_SECRETS_KEY has your key, and castor would not read a file with a new one. Unset the variable first\n", .{});
            return error.Refused;
        }
        const path = file.path() catch |err| return secret_store.refuse_file("use", "the file of your keys", err);
        return if (is_rotation) commands.rotate(file, path) else commands.keygen(file, path, arguments[0]);
    }

    /// A second run changes nothing, so a script can always start with this command.
    fn keygen(commands: SecretCommands, file: KeyFile, path: []const u8, name: []const u8) Error!void {
        const shown: VisibleText = .{ .text = path };
        const keys = file.read_file() catch |err| {
            if (err != error.FileNotFound) return secret_store.refuse_file("use", path, err);
            file.create(commands.crypto, name) catch |other| return secret_store.refuse_file("write", path, other);
            std.debug.print("castor: made a private key for {s} in {f}. Keep a copy, because castor cannot make the same key again\n", .{ name, shown });
            return;
        };
        std.debug.print("castor: you have a key already, for {s} in {f}\n", .{ keys[0].name, shown });
    }

    fn rotate(commands: SecretCommands, file: KeyFile, path: []const u8) Error!void {
        file.rotate(commands.crypto) catch |err| return secret_store.refuse_file("change", path, if (err == error.FileNotFound) error.NoKey else err);
        std.debug.print("castor: put a new private key before the old one in {f}. Write your new public key into a file with castor secrets public-key. Then run castor secrets replace-reader with it for each of your encrypted files, and delete the old key\n", .{VisibleText{ .text = path }});
    }

    fn print_public_key(commands: SecretCommands) Error!void {
        const keys = try commands.read_keys();
        const public_key = secret_file.keys.public_key(commands.crypto, &keys[0]);
        const line = try std.mem.concat(commands.arena, u8, &.{ try public_key.to_text(commands.arena), "\n" });
        Io.File.stdout().writeStreamingAll(commands.io, line) catch |err| return secret_store.refuse_file("write", "the standard output", err);
    }

    fn add_reader(commands: SecretCommands, store: SecretStore, key_path: []const u8) Error!void {
        const added = try commands.read_public_key(key_path);
        const opened = try store.open_existing();
        const old = opened.contents.readers;
        try refuse_known_key(store, old, &added);
        if (readers.find_name(old, added.name) != null) {
            return refuse_reader(store, added.name, "is a reader already, with another public key. If it is the same person with a new key, use castor secrets replace-reader. If it is another person, they need a key with another name");
        }
        var contents = opened.contents;
        const reader = readers.add(commands.crypto, &contents.data_key, added) catch |err| return secret_store.refuse_file("use", key_path, err);
        contents.readers = try std.mem.concat(commands.arena, Reader, &.{ old, &.{reader} });
        try store.save(&opened, &contents);
        std.debug.print("castor: {s} can now read {f}\n", .{ added.name, VisibleText{ .text = store.path } });
    }

    fn replace_reader(commands: SecretCommands, store: SecretStore, key_path: []const u8) Error!void {
        const added = try commands.read_public_key(key_path);
        const opened = try store.open_existing();
        try refuse_known_key(store, opened.contents.readers, &added);
        try commands.change_reader(store, &opened, added.name, .{ .public_key = added, .path = key_path });
        std.debug.print("castor: {s} has a new public key in {f}. The old private key still opens the versions in git, so change the secrets if another person may have it\n", .{ added.name, VisibleText{ .text = store.path } });
    }

    fn remove_reader(commands: SecretCommands, store: SecretStore, name: []const u8) Error!void {
        const opened = try store.open_existing();
        try commands.change_reader(store, &opened, name, null);
        std.debug.print("castor: {s} cannot read {f} any more, but can still read the old versions in git. Change the secrets too\n", .{ name, VisibleText{ .text = store.path } });
    }

    const NewKey = struct { public_key: PublicKey, path: []const u8 };

    /// Puts a public key in the place of a reader, or removes the reader. The data key is new, because the old reader knows the
    /// old one.
    fn change_reader(commands: SecretCommands, store: SecretStore, opened: *const Opened, name: []const u8, new: ?NewKey) Error!void {
        const old = opened.contents.readers;
        if (readers.find_name(old, name) == null) return refuse_reader(store, name, "is no reader of it");
        var public_keys: std.ArrayList(PublicKey) = .empty;
        for (old) |*reader| {
            const is_changed = std.mem.eql(u8, reader.public_key.name, name);
            try public_keys.append(commands.arena, if (is_changed) (new orelse continue).public_key else reader.public_key);
        }
        const contents = secret_file.with_readers(commands.arena, commands.crypto, opened.contents.values, public_keys.items) catch |err| {
            // castor checked the other keys when it opened the file.
            return secret_store.refuse_file("use", if (new) |key| key.path else store.path, err);
        };
        try store.save(opened, &contents);
    }

    fn read_public_key(commands: SecretCommands, path: []const u8) Error!PublicKey {
        const text = Io.Dir.cwd().readFileAlloc(commands.io, path, commands.arena, .limited(castor.limits.secret_key_file_bytes_max)) catch |err| {
            return secret_store.refuse_file("read", path, if (err == error.StreamTooLong) error.NotPublicKey else err);
        };
        if (std.mem.find(u8, text, secret_file.PrivateKey.prefix) != null) return secret_store.refuse_file("use", path, error.PrivateKeyGiven);
        const line = std.mem.trim(u8, text, " \t\r\n");
        if (std.mem.findScalar(u8, line, '\n') != null) return secret_store.refuse_file("use", path, error.NotPublicKey);
        return PublicKey.parse(line) catch |err| return secret_store.refuse_file("use", path, if (err == error.NotKey) error.NotPublicKey else err);
    }

    fn set(commands: SecretCommands, store: SecretStore, names: []const []const u8) Error!void {
        const opened = try store.open();
        const path = try std.mem.join(commands.arena, ".", names);
        const value = try commands.read_value(path);
        var contents = opened.contents;
        contents.values = put(commands.arena, opened.contents.values, names, value) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.HasNames, error.IsValue => {
                const problem = if (err == error.HasNames) "other names are below it. Add the names that lead to one value" else "a name on the way has a value, so no name can be below it";
                std.debug.print("castor: cannot write a value at {f}: {s}\n", .{ VisibleText{ .text = path }, problem });
                return error.Refused;
            },
        };
        secret_file.check(contents.values) catch |err| return store.refuse("write", err);
        try store.save(&opened, &contents);
        std.debug.print("castor: encrypted the value of {f} in {f}\n", .{ VisibleText{ .text = path }, VisibleText{ .text = store.path } });
    }

    fn read_value(commands: SecretCommands, names: []const u8) error{ Refused, OutOfMemory }![]const u8 {
        const value = secret_input.read(commands.io, commands.arena, names) catch |err| return secret_store.refuse_file("read", "the standard input", err);
        const problem = if (value.len == 0) "the value is empty" else if (!std.unicode.utf8ValidateSlice(value)) "the value is not UTF-8" else return value;
        std.debug.print("castor: {s}\n", .{problem});
        return error.Refused;
    }

    fn edit(commands: SecretCommands, store: SecretStore) Error!void {
        const opened = try store.open();
        const before = try secret_file.to_text(commands.arena, opened.contents.values);
        var editor = SecretEditor.init(commands.io, commands.arena, commands.environment, std.fs.path.basename(store.path)) catch |err| return store.refuse("edit", err);
        // Only after castor wrote the file, so that a person can correct the text when castor refuses it.
        defer editor.deinit();
        editor.write(before) catch |err| return store.refuse("edit", err);
        while (true) {
            return commands.edit_once(store, &editor, &opened, before) catch |err| {
                if (err == error.OutOfMemory or !try commands.wants_to_continue(store, &opened)) return err;
                continue;
            };
        }
    }

    fn edit_once(commands: SecretCommands, store: SecretStore, editor: *const SecretEditor, opened: *const Opened, before: []const u8) error{ Refused, OutOfMemory }!void {
        const text = editor.edit() catch |err| return store.refuse("edit", err);
        const path: VisibleText = .{ .text = store.path };
        if (!std.mem.eql(u8, text, before)) {
            var contents = opened.contents;
            contents.values = try commands.parse(text);
            try store.save(opened, &contents);
            std.debug.print("castor: encrypted your change in {f}\n", .{path});
        } else if (opened.text == null) {
            std.debug.print("castor: you wrote no value, so castor did not make {f}\n", .{path});
        } else {
            std.debug.print("castor: you changed nothing, so castor did not write {f}. If your editor is still open, set EDITOR to a command that waits, such as \"code --wait\"\n", .{path});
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
    fn wants_to_continue(commands: SecretCommands, store: SecretStore, opened: *const Opened) error{OutOfMemory}!bool {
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

fn refuse_known_key(store: SecretStore, old: []const Reader, public_key: *const PublicKey) error{Refused}!void {
    if (readers.find_key(old, public_key)) |reader| return refuse_reader(store, reader.public_key.name, "has this public key already");
}

fn refuse_reader(store: SecretStore, name: []const u8, problem: []const u8) error{Refused} {
    std.debug.print("castor: cannot change {f}: {f} {s}\n", .{ VisibleText{ .text = store.path }, VisibleText{ .text = name }, problem });
    return error.Refused;
}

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
