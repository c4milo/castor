//! Encrypts files of secrets, decrypts them, and refuses the ones that somebody changed.
const std = @import("std");
const stdx = @import("stdx");
const secret_file = @import("secret_file");

const Key = secret_file.Key;
const Members = secret_file.Members;

const key: Key = .{ .bytes = @splat(1) };
const other_key: Key = .{ .bytes = @splat(2) };
const plain = "{\"bmc\": {\"web-1\": \"hunter2\", \"web-2\": \"hunter3\"}, \"token\": \"hunter4\"}";

const Fixture = struct {
    arena_state: std.heap.ArenaAllocator,
    /// The same random numbers in each run.
    generator: std.Random.DefaultPrng,
    crypto: stdx.crypto.Context,
    /// Of the value that castor cannot decrypt.
    place: []const u8 = "",

    fn init(fixture: *Fixture) void {
        fixture.* = .{ .arena_state = .init(std.testing.allocator), .generator = .init(1), .crypto = undefined };
        fixture.crypto = stdx.crypto.init(.detect(), .init(&fixture.generator, fill));
    }

    fn fill(generator: *std.Random.DefaultPrng, out: []u8) void {
        generator.random().bytes(out);
    }

    fn deinit(fixture: *Fixture) void {
        fixture.arena_state.deinit();
    }

    fn arena(fixture: *Fixture) std.mem.Allocator {
        return fixture.arena_state.allocator();
    }

    fn encrypt(fixture: *Fixture, text: []const u8, earlier: ?secret_file.Earlier) ![]const u8 {
        return secret_file.encrypt(fixture.arena(), &fixture.crypto, &key, try secret_file.parse(fixture.arena(), text), earlier);
    }

    fn decrypt(fixture: *Fixture, keys: []const Key, text: []const u8) !Members {
        return secret_file.decrypt(fixture.arena(), &fixture.crypto, keys, try secret_file.parse_encrypted(fixture.arena(), text), &fixture.place);
    }
};

test "castor reads what it writes, and the file has only the names" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const text = try fixture.encrypt(plain, null);
    try std.testing.expect(std.mem.find(u8, text, "hunter") == null);
    try std.testing.expect(std.mem.find(u8, text, "\"web-1\": \"cose:2GCE") != null);
    const values = try fixture.decrypt(&.{ other_key, key }, text);
    try std.testing.expectEqualStrings("hunter3", try secret_file.find(values, &.{ "bmc", "web-2" }));
    try std.testing.expectEqualStrings("hunter4", try secret_file.find(values, &.{"token"}));
    try std.testing.expectError(error.OtherKey, fixture.decrypt(&.{other_key}, text));
    try std.testing.expectEqualStrings("bmc.web-1", fixture.place);
    try std.testing.expectError(error.OtherKey, fixture.decrypt(&.{}, text));
}

test "a value that stays the same keeps its encrypted text" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const encrypted = try secret_file.parse_encrypted(fixture.arena(), try fixture.encrypt(plain, null));
    const earlier: secret_file.Earlier = .{ .values = try secret_file.parse(fixture.arena(), plain), .encrypted = encrypted };
    // `token` was a value and is an object now, and `bmc.web-3` is new.
    const text = try fixture.encrypt("{\"bmc\": {\"web-1\": \"hunter2\", \"web-2\": \"new\", \"web-3\": \"hunter2\"}, \"token\": {\"a\": \"hunter4\"}}", earlier);
    const after = try secret_file.parse_encrypted(fixture.arena(), text);
    const first: []const []const u8 = &.{ "bmc", "web-1" };
    const second: []const []const u8 = &.{ "bmc", "web-2" };
    try std.testing.expectEqualStrings(try secret_file.find(encrypted, first), try secret_file.find(after, first));
    try std.testing.expect(!std.mem.eql(u8, try secret_file.find(encrypted, second), try secret_file.find(after, second)));
    const values = try fixture.decrypt(&.{key}, text);
    try std.testing.expectEqualStrings("hunter2", try secret_file.find(values, &.{ "bmc", "web-3" }));
    try std.testing.expectEqualStrings("hunter4", try secret_file.find(values, &.{ "token", "a" }));
}

test "a changed or moved value is an error" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const text = try fixture.encrypt(plain, null);
    for ([_][2][]const u8{
        .{ "\"web-1\"", "\"web-3\"" },
        .{ "\"bmc\"", "\"bmb\"" },
        // The first bytes of the message, an invalid character of base64, and a message that is cut.
        .{ "cose:2GCE", "cose:2GCF" },
        .{ "cose:2GCE", "cose:!GCE" },
        .{ "cose:2GCE", "cose:" },
    }) |change| {
        const changed = try std.mem.replaceOwned(u8, fixture.arena(), text, change[0], change[1]);
        try std.testing.expectError(error.Changed, fixture.decrypt(&.{key}, changed));
    }
    // The names `a`, `b` and the name `ab` lead to two places.
    const nested = try fixture.encrypt("{\"a\": {\"b\": \"1\"}}", null);
    const sealed = try secret_file.find(try secret_file.parse_encrypted(fixture.arena(), nested), &.{ "a", "b" });
    try std.testing.expectError(error.Changed, fixture.decrypt(&.{key}, try std.fmt.allocPrint(fixture.arena(), "{{\"ab\": \"{s}\"}}", .{sealed})));
}

test "the texts that are no file of secrets" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const arena = fixture.arena();
    for ([_]struct { []const u8, secret_file.ParseError }{
        .{ "", error.NotJson },
        .{ "[]", error.NotJson },
        .{ "{\"a\": b}", error.NotJson },
        .{ "{\"a\": \"1\", \"a\": \"2\"}", error.DuplicateName },
        .{ "{\"\": \"1\"}", error.InvalidName },
        .{ "{\"a\\u0000b\": \"1\"}", error.InvalidName },
        .{ "{\"a\": 1}", error.NotText },
        .{ "{\"a\": [\"1\"]}", error.NotText },
        .{ "{\"a\": {\"b\": null}}", error.NotText },
        .{ "{\"a\": \"\"}", error.EmptyValue },
        .{ "{\"a\": \"1\", \"b\": {}}", error.EmptyObject },
        .{ "{\"a\":" ** 33 ++ "\"1\"" ++ "}" ** 33, error.TooDeep },
        .{ "{\"" ++ "a" ** 1010 ++ "\": \"1\"}", error.LongNames },
    }) |case| try std.testing.expectError(case[1], secret_file.parse(arena, case[0]));
    try std.testing.expectError(error.NotEncrypted, secret_file.parse_encrypted(arena, plain));
}

test "the largest names and the longest value" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    for ([_][]const u8{ "{\"a\":" ** 32 ++ "\"1\"" ++ "}" ** 32, "{\"" ++ "a" ** 1009 ++ "\": \"1\"}", "{}" }) |text| {
        _ = try fixture.decrypt(&.{key}, try fixture.encrypt(text, null));
    }
    const longest = try fixture.arena().alloc(u8, stdx.crypto.cose.secret_len_max + 1);
    @memset(longest, 'a');
    var values: Members = .empty;
    try values.put(fixture.arena(), "a", .{ .string = longest[1..] });
    _ = try fixture.decrypt(&.{key}, try secret_file.encrypt(fixture.arena(), &fixture.crypto, &key, values, null));
    try values.put(fixture.arena(), "a", .{ .string = longest });
    try std.testing.expectError(error.LongValue, secret_file.encrypt(fixture.arena(), &fixture.crypto, &key, values, null));
}

test "the names that lead to no value" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const values = try secret_file.parse(fixture.arena(), plain);
    try std.testing.expectError(error.NoSuchName, secret_file.find(values, &.{ "bmc", "web-3" }));
    try std.testing.expectError(error.NoSuchName, secret_file.find(values, &.{ "token", "a" }));
    try std.testing.expectError(error.NotOneValue, secret_file.find(values, &.{"bmc"}));
}
