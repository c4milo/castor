//! Opens the decrypted text in the editor of a person. The text is in a folder that only this person can open. castor
//! deletes the folder after the editor closes, also after Ctrl-C. It cannot do so after SIGKILL.
const std = @import("std");
const castor = @import("castor");
const secret_keys = @import("secret_keys.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Signal = std.posix.SIG;

/// It needs a terminal, so castor starts it only with one.
const default_editor = "vi";

pub const SecretEditor = struct {
    io: Io,
    arena: Allocator,
    environment: *const std.process.Environ.Map,
    folder_path: []const u8,
    /// The path of the decrypted file.
    path: []const u8,

    /// Makes the folder. `name` is the name of the encrypted file, so that the editor knows the format.
    pub fn init(io: Io, arena: Allocator, environment: *const std.process.Environ.Map, name: []const u8) !SecretEditor {
        // From here on, a signal cannot end castor before `deinit`. The editor still gets it.
        for (kept_signals) |signal| std.posix.sigaction(signal, &.{ .handler = .{ .handler = ignore }, .mask = std.posix.sigemptyset(), .flags = std.posix.SA.RESTART }, null);
        var random: [16]u8 = undefined;
        io.random(&random);
        // A relative path would put the plain text into the current folder, which can be a repository.
        const variable = environment.get("TMPDIR") orelse "";
        const parent = if (std.fs.path.isAbsolute(variable)) variable else "/tmp";
        const folder_path = try std.fs.path.join(arena, &.{ parent, try std.fmt.allocPrint(arena, "castor-{x}", .{&random}) });
        const path = try std.fs.path.join(arena, &.{ folder_path, name });
        try Io.Dir.cwd().createDir(io, folder_path, .fromMode(0o700));
        return .{
            .io = io,
            .arena = arena,
            .environment = environment,
            .folder_path = folder_path,
            .path = path,
        };
    }

    /// Deletes the decrypted text, and what the editor put beside it.
    pub fn deinit(editor: *SecretEditor) void {
        Io.Dir.cwd().deleteTree(editor.io, editor.folder_path) catch |err| {
            std.debug.print("castor: cannot delete {f}, which has the secrets as plain text: {s}\n", .{ castor.VisibleText{ .text = editor.folder_path }, @errorName(err) });
        };
        editor.* = undefined;
    }

    pub fn write(editor: *const SecretEditor, text: []const u8) !void {
        try Io.Dir.cwd().writeFile(editor.io, .{ .sub_path = editor.path, .data = text, .flags = .{ .exclusive = true, .permissions = .fromMode(0o600) } });
    }

    /// Waits until the person closes the editor, and returns the text.
    pub fn edit(editor: *const SecretEditor) ![]const u8 {
        // The variable can have options, such as `code --wait`, so a shell reads it, as git does.
        const script = try std.fmt.allocPrint(editor.arena, "{s} \"$@\"", .{try editor.command()});
        // The editor and its plugins do not need the private key.
        var environment = try editor.environment.clone(editor.arena);
        _ = environment.swapRemove(secret_keys.key_variable);
        var child = try std.process.spawn(editor.io, .{ .argv = &.{ "/bin/sh", "-c", script, "castor", editor.path }, .environ_map = &environment });
        const term = try child.wait(editor.io);
        if (term != .exited or term.exited != 0) return error.EditorFailed;
        return Io.Dir.cwd().readFileAlloc(editor.io, editor.path, editor.arena, .limited(castor.limits.secret_file_bytes_max + 1));
    }

    fn command(editor: *const SecretEditor) ![]const u8 {
        const text = editor.environment.get("EDITOR") orelse "";
        if (text.len > 0) return text;
        return if (try Io.File.stdin().isTty(editor.io)) default_editor else error.NoEditor;
    }
};

const kept_signals = [_]Signal{ .INT, .QUIT, .TERM, .HUP };

fn ignore(_: Signal) callconv(.c) void {}
