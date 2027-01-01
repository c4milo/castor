//! The private keys of the person who runs castor. castor uses the first one for a new file. The others only decrypt, while the
//! person changes their key.
const std = @import("std");
const castor = @import("castor");
const safe_file = @import("safe_file.zig");
const secret_file = @import("secret_file");
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;
const Environment = std.process.Environ.Map;
const Io = std.Io;
const PrivateKey = secret_file.PrivateKey;

pub const key_variable = "CASTOR_SECRETS_KEY";
/// Only the owner can use the folder and the file.
const private_folder: Io.File.Permissions = .fromMode(0o700);
const private_file: Io.File.Permissions = .fromMode(0o600);

pub const KeyFile = struct {
    io: Io,
    arena: Allocator,
    environment: *const Environment,

    /// The path in CASTOR_SECRETS_KEY_FILE, or the default one.
    pub fn path(file: KeyFile) error{ NoHomeFolder, KeyInPath, OutOfMemory }![]const u8 {
        if (file.variable("CASTOR_SECRETS_KEY_FILE")) |text| {
            // A message would show the key, and a new file would have it as its name.
            return if (std.mem.find(u8, text, PrivateKey.prefix) != null) error.KeyInPath else text;
        }
        const end = "castor/secrets.key";
        if (file.variable("XDG_CONFIG_HOME")) |folder| return std.fs.path.join(file.arena, &.{ folder, end });
        const home = file.variable("HOME") orelse return error.NoHomeFolder;
        return std.fs.path.join(file.arena, &.{ home, ".config", end });
    }

    /// Whether the keys come from a variable, as on a computer that runs CI. castor then reads no file.
    pub fn has_variable(file: KeyFile) bool {
        return file.variable(key_variable) != null;
    }

    /// The keys, with the current one first.
    pub fn read(file: KeyFile) ![]const PrivateKey {
        if (file.variable(key_variable)) |text| return file.parse(text);
        return file.read_file() catch |err| switch (err) {
            error.FileNotFound => error.NoKey,
            else => err,
        };
    }

    pub fn read_file(file: KeyFile) ![]const PrivateKey {
        const file_path = try file.path();
        const keys = try file.parse(try file.read_text(file_path));
        const mode = (try Io.Dir.cwd().statFile(file.io, file_path, .{})).permissions.toMode();
        const others = 0o077;
        if (mode & others != 0) std.debug.print("castor: warning: other people on this computer can use {f}. Run chmod 600 on it\n", .{castor.VisibleText{ .text = file_path }});
        return keys;
    }

    fn read_text(file: KeyFile, file_path: []const u8) ![]const u8 {
        return Io.Dir.cwd().readFileAlloc(file.io, file_path, file.arena, .limited(castor.limits.secret_key_file_bytes_max + 1)) catch |err| switch (err) {
            error.StreamTooLong => error.LongKeyFile,
            else => err,
        };
    }

    /// Each line has a key, or a comment after `#`.
    fn parse(file: KeyFile, text: []const u8) error{ NotKey, InvalidOwner, EmptyKeyFile, OutOfMemory }![]const PrivateKey {
        var keys: std.ArrayList(PrivateKey) = .empty;
        var lines = std.mem.tokenizeAny(u8, text, "\r\n");
        while (lines.next()) |line| {
            const trimmed = std.mem.trim(u8, line, " \t");
            if (trimmed.len == 0 or trimmed[0] == '#') continue;
            try keys.append(file.arena, try .parse(trimmed));
        }
        return if (keys.items.len > 0) keys.items else error.EmptyKeyFile;
    }

    /// Writes a new key into a new file.
    pub fn create(file: KeyFile, crypto: *const stdx.crypto.Context, name: []const u8) !void {
        const file_path = try file.path();
        if (std.fs.path.dirname(file_path)) |folder| _ = try Io.Dir.cwd().createDirPathStatus(file.io, folder, private_folder);
        try file.write(file_path, try file.new_lines(crypto, name), false);
    }

    /// Puts a new key with the same name before the old ones.
    pub fn rotate(file: KeyFile, crypto: *const stdx.crypto.Context) !void {
        // The new file goes to where a symbolic link leads, so that the link stays.
        const file_path = try Io.Dir.cwd().realPathFileAlloc(file.io, try file.path(), file.arena);
        const locked = try safe_file.lock(file.io, file_path);
        defer locked.close(file.io);
        const old = try file.read_text(file_path);
        const keys = try file.parse(old);
        try file.write(file_path, try std.mem.concat(file.arena, u8, &.{ try file.new_lines(crypto, keys[0].name), old }), true);
    }

    fn write(file: KeyFile, file_path: []const u8, text: []const u8, replace: bool) !void {
        if (text.len > castor.limits.secret_key_file_bytes_max) return error.LongKeyFile;
        var created = try safe_file.start(file.io, file_path, text, private_file, replace);
        defer created.deinit(file.io);
        if (replace) try created.replace(file.io) else try created.link(file.io);
    }

    /// The date tells a person which of several keys is the old one.
    fn new_lines(file: KeyFile, crypto: *const stdx.crypto.Context, name: []const u8) Allocator.Error![]const u8 {
        const key = secret_file.keys.create(crypto, name);
        const now: std.time.epoch.EpochSeconds = .{ .secs = @intCast(Io.Timestamp.now(file.io, .real).toSeconds()) };
        const year_day = now.getEpochDay().calculateYearDay();
        const month_day = year_day.calculateMonthDay();
        return std.fmt.allocPrint(file.arena, "# Made on {d:0>4}-{d:0>2}-{d:0>2}\n{s}\n", .{ year_day.year, month_day.month.numeric(), month_day.day_index + 1, try key.to_text(file.arena) });
    }

    fn variable(file: KeyFile, name: []const u8) ?[]const u8 {
        const text = file.environment.get(name) orelse return null;
        return if (text.len > 0) text else null;
    }
};
