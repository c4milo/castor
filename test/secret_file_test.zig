//! Encrypts files of secrets, decrypts them, and refuses the ones that somebody changed.
const std = @import("std");
const stdx = @import("stdx");
const secret_file = @import("secret_file");

const Contents = secret_file.Contents;
const Members = secret_file.Members;
const PrivateKey = secret_file.PrivateKey;
const PublicKey = secret_file.PublicKey;

const ana: PrivateKey = .{ .bytes = @splat(1), .name = "ana" };
const ben: PrivateKey = .{ .bytes = @splat(2), .name = "ben" };
const eve: PrivateKey = .{ .bytes = @splat(3), .name = "eve" };
const plain = "{\"bmc\": {\"web-1\": \"hunter2\", \"web-2\": \"hunter3\"}, \"token\": \"hunter4\"}";

test {
    // stdx's C code links only together with its Zig part. `-Dtest-filter` can leave out every test that uses that part.
    _ = &stdx.crypto.init;
}

const Fixture = struct {
    arena_state: std.heap.ArenaAllocator,
    /// The same random numbers in each run.
    generator: std.Random.DefaultPrng,
    crypto: stdx.crypto.Context,
    /// Of the value or the reader that castor cannot decrypt.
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

    /// The contents of a file that ana and ben can read.
    fn contents(fixture: *Fixture, text: []const u8) !Contents {
        const public_keys = [_]PublicKey{ fixture.public_key(ana), fixture.public_key(ben) };
        return secret_file.with_readers(fixture.arena(), &fixture.crypto, try secret_file.parse(fixture.arena(), text), &public_keys);
    }

    fn public_key(fixture: *Fixture, key: PrivateKey) PublicKey {
        return secret_file.keys.public_key(&fixture.crypto, &key);
    }

    fn encrypt(fixture: *Fixture, text: []const u8) ![]const u8 {
        return secret_file.encrypt(fixture.arena(), &fixture.crypto, &try fixture.contents(text), null);
    }

    fn decrypt(fixture: *Fixture, keys: []const PrivateKey, text: []const u8) !Members {
        const file = try secret_file.parse_encrypted(fixture.arena(), text);
        return (try secret_file.decrypt(fixture.arena(), &fixture.crypto, keys, file, &fixture.place)).values;
    }

    /// The file with its readers changed by a person who has no private key.
    fn with_json_readers(fixture: *Fixture, text: []const u8, json_readers: Members) ![]const u8 {
        const json = try std.json.parseFromSliceLeaky(std.json.Value, fixture.arena(), text, .{});
        var file = json.object;
        try file.put(fixture.arena(), "readers", .{ .object = json_readers });
        return secret_file.to_text(fixture.arena(), file);
    }

    fn expect_changed_reader(fixture: *Fixture, text: []const u8, readers: []const secret_file.Reader, place: []const u8) !void {
        const changed = try fixture.with_json_readers(text, try secret_file.readers.to_json(fixture.arena(), readers));
        try std.testing.expectError(error.ReaderChanged, fixture.decrypt(&.{ana}, changed));
        try std.testing.expectEqualStrings(place, fixture.place);
    }
};

test "castor reads what it writes, and the file has only the names" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const text = try fixture.encrypt(plain);
    try std.testing.expect(std.mem.find(u8, text, "hunter") == null);
    try std.testing.expect(std.mem.find(u8, text, "\"web-1\": \"cose:2GCE") != null);
    _ = try fixture.decrypt(&.{ana}, text);
    const values = try fixture.decrypt(&.{ eve, ben }, text);
    try std.testing.expectEqualStrings("hunter3", try secret_file.find(values, &.{ "bmc", "web-2" }));
    try std.testing.expectEqualStrings("hunter4", try secret_file.find(values, &.{"token"}));
    try std.testing.expectError(error.NotReader, fixture.decrypt(&.{eve}, text));
    try std.testing.expectError(error.NotReader, fixture.decrypt(&.{}, text));
}

test "a reader that a person adds or changes without a key is an error" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const text = try fixture.encrypt(plain);
    const file = try secret_file.parse_encrypted(fixture.arena(), text);
    const right = file.readers;
    // eve has a file with the same names and another data key, and takes a reader from it.
    const other = try secret_file.readers.add(&fixture.crypto, &secret_file.readers.create_data_key(&fixture.crypto), fixture.public_key(eve));
    try fixture.expect_changed_reader(text, &.{ right[0], right[1], other }, "readers.eve");
    // The public key of eve in the place of the one of ben, and another name for ben.
    var changed = right[1];
    changed.public_key.bytes = fixture.public_key(eve).bytes;
    try fixture.expect_changed_reader(text, &.{ right[0], changed }, "readers.ben");
    changed = right[1];
    changed.public_key.name = "eve";
    try fixture.expect_changed_reader(text, &.{ right[0], changed }, "readers.eve");
    // Ben cannot open this data key, and ana sees it too.
    changed = right[1];
    changed.data_key[0] ^= 1;
    try fixture.expect_changed_reader(text, &.{ right[0], changed }, "readers.ben");
    // The data key of ben, and a data key of X-Wing that nobody made.
    changed = right[0];
    changed.data_key = right[1].data_key;
    try fixture.expect_changed_reader(text, &.{ changed, right[1] }, "readers.ana");
    @memset(&changed.data_key, 0);
    try fixture.expect_changed_reader(text, &.{ changed, right[1] }, "readers.ana");
    // A data key of zeros, which would stop castor, and another one that somebody else chose.
    changed.data_key = try secret_file.readers.encrypt_data_key(&fixture.crypto, &@splat(0), &right[0].public_key);
    try fixture.expect_changed_reader(text, &.{ changed, right[1] }, "readers.ana");
    try fixture.expect_changed_reader(text, &.{ try secret_file.readers.add(&fixture.crypto, &@splat(1), right[0].public_key), right[1] }, "readers.ben");
    // Without ben, the rest of the file stays as it is.
    _ = try fixture.decrypt(&.{ana}, try fixture.with_json_readers(text, try secret_file.readers.to_json(fixture.arena(), right[0..1])));
}

test "a new data key shuts out the old readers, and a new reader needs no new data key" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const arena = fixture.arena();
    const text = try fixture.encrypt(plain);
    const old = try secret_file.parse_encrypted(arena, text);
    var contents = try secret_file.decrypt(arena, &fixture.crypto, &.{ana}, old, &fixture.place);
    contents.readers = &.{ old.readers[0], old.readers[1], try secret_file.readers.add(&fixture.crypto, &contents.data_key, fixture.public_key(eve)) };
    const added = try secret_file.encrypt(arena, &fixture.crypto, &contents, .{ .values = contents.values, .encrypted = old.secrets });
    _ = try fixture.decrypt(&.{eve}, added);
    const names: []const []const u8 = &.{"token"};
    const before = try secret_file.find(old.secrets, names);
    try std.testing.expectEqualStrings(before, try secret_file.find((try secret_file.parse_encrypted(arena, added)).secrets, names));

    const without_eve = try secret_file.with_readers(arena, &fixture.crypto, contents.values, &.{fixture.public_key(ana)});
    const removed = try secret_file.encrypt(arena, &fixture.crypto, &without_eve, null);
    _ = try fixture.decrypt(&.{ana}, removed);
    try std.testing.expectError(error.NotReader, fixture.decrypt(&.{eve}, removed));
    // The entry that eve had in the old file, and an old value, do not open with the new data key.
    try fixture.expect_changed_reader(removed, &.{ without_eve.readers[0], contents.readers[2] }, "readers.eve");
    const replayed = try std.mem.replaceOwned(u8, arena, removed, try secret_file.find((try secret_file.parse_encrypted(arena, removed)).secrets, names), before);
    try std.testing.expectError(error.Changed, fixture.decrypt(&.{ana}, replayed));
    try std.testing.expectEqualStrings("token", fixture.place);
}

test "a public key that no private key has" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    var wrong = fixture.public_key(eve);
    @memset(wrong.bytes[wrong.bytes.len - 32 ..], 0);
    try std.testing.expectError(error.WrongPublicKey, secret_file.with_readers(fixture.arena(), &fixture.crypto, .empty, &.{wrong}));
}

test "a public key is the same after it was text" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const key = secret_file.keys.create(&fixture.crypto, "ana@example.com");
    const private = try PrivateKey.parse(try key.to_text(fixture.arena()));
    try std.testing.expectEqualStrings("ana@example.com", private.name);
    const public = try PublicKey.parse(try fixture.public_key(private).to_text(fixture.arena()));
    try std.testing.expectEqualSlices(u8, &fixture.public_key(key).bytes, &public.bytes);
}

test "a value that stays the same keeps its encrypted text" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    var contents = try fixture.contents(plain);
    const encrypted = (try secret_file.parse_encrypted(fixture.arena(), try secret_file.encrypt(fixture.arena(), &fixture.crypto, &contents, null))).secrets;
    const earlier: secret_file.Earlier = .{ .values = contents.values, .encrypted = encrypted };
    // `token` was a value and is an object now, and `bmc.web-3` is new.
    contents.values = try secret_file.parse(fixture.arena(), "{\"bmc\": {\"web-1\": \"hunter2\", \"web-2\": \"new\", \"web-3\": \"hunter2\"}, \"token\": {\"a\": \"hunter4\"}}");
    const text = try secret_file.encrypt(fixture.arena(), &fixture.crypto, &contents, earlier);
    const after = (try secret_file.parse_encrypted(fixture.arena(), text)).secrets;
    const first: []const []const u8 = &.{ "bmc", "web-1" };
    const second: []const []const u8 = &.{ "bmc", "web-2" };
    try std.testing.expectEqualStrings(try secret_file.find(encrypted, first), try secret_file.find(after, first));
    try std.testing.expect(!std.mem.eql(u8, try secret_file.find(encrypted, second), try secret_file.find(after, second)));
    const values = try fixture.decrypt(&.{ana}, text);
    try std.testing.expectEqualStrings("hunter2", try secret_file.find(values, &.{ "bmc", "web-3" }));
    try std.testing.expectEqualStrings("hunter4", try secret_file.find(values, &.{ "token", "a" }));
}

test "a changed or moved value is an error" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const text = try fixture.encrypt(plain);
    for ([_][2][]const u8{
        .{ "\"web-1\"", "\"web-3\"" },
        .{ "\"bmc\"", "\"bmb\"" },
        // The first bytes of the message, an invalid character of base64, and a message that is cut.
        .{ "cose:2GCE", "cose:2GCF" },
        .{ "cose:2GCE", "cose:!GCE" },
        .{ "cose:2GCE", "cose:" },
    }) |change| {
        const changed = try std.mem.replaceOwned(u8, fixture.arena(), text, change[0], change[1]);
        try std.testing.expectError(error.Changed, fixture.decrypt(&.{ana}, changed));
    }
    // The names `a`, `b` and the name `ab` lead to two places.
    const nested = try fixture.encrypt("{\"a\": {\"b\": \"1\"}}");
    const sealed = try secret_file.find((try secret_file.parse_encrypted(fixture.arena(), nested)).secrets, &.{ "a", "b" });
    var moved = (try std.json.parseFromSliceLeaky(std.json.Value, fixture.arena(), nested, .{})).object;
    var members: Members = .empty;
    try members.put(fixture.arena(), "ab", .{ .string = sealed });
    try moved.put(fixture.arena(), "secrets", .{ .object = members });
    try std.testing.expectError(error.Changed, fixture.decrypt(&.{ana}, try secret_file.to_text(fixture.arena(), moved)));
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
}

test "the texts that are no encrypted file" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const arena = fixture.arena();
    const right = try fixture.encrypt("{\"a\": \"1\"}");
    for ([_]struct { []const u8, []const u8, secret_file.ReadError }{
        .{ "\"secrets\"", "\"secret\"", error.NotSecretFile },
        .{ "\"readers\"", "\"reader\"", error.NotSecretFile },
        .{ "\"secrets\": {", "\"more\": {}, \"secrets\": {", error.NotSecretFile },
        .{ "\"cose:", "\"", error.NotEncrypted },
        .{ "\"ana\"", "\"ana b\"", error.InvalidReader },
        .{ "\"tag\"", "\"tags\"", error.InvalidReader },
        .{ "\"tag\"", "\"more\": \"\", \"tag\"", error.InvalidReader },
        .{ "\"tag\": \"", "\"tag\": \"AAAA", error.InvalidReader },
        .{ "\"tag\": \"2GCE", "\"tag\": \"!GCE", error.InvalidReader },
    }) |case| {
        const text = try std.mem.replaceOwned(u8, arena, right, case[0], case[1]);
        try std.testing.expectError(case[2], secret_file.parse_encrypted(arena, text));
    }
    try std.testing.expectError(error.NotSecretFile, secret_file.parse_encrypted(arena, plain));
    try std.testing.expectError(error.NotSecretFile, secret_file.parse_encrypted(arena, "{\"readers\": \"\", \"secrets\": {}}"));
    try std.testing.expectError(error.NoReader, secret_file.parse_encrypted(arena, "{\"readers\": {}, \"secrets\": {}}"));
}

test "the most readers" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    const arena = fixture.arena();
    const max = secret_file.readers.readers_max;
    var public_keys: [max + 1]PublicKey = @splat(fixture.public_key(ana));
    for (public_keys[1..], 1..) |*public_key, index| public_key.name = try std.fmt.allocPrint(arena, "{d:0>64}", .{index});
    for ([_]usize{ max, max + 1 }) |count| {
        const contents = try secret_file.with_readers(arena, &fixture.crypto, .empty, public_keys[0..count]);
        const text = try secret_file.encrypt(arena, &fixture.crypto, &contents, null);
        if (count > max) try std.testing.expectError(error.TooManyReaders, fixture.decrypt(&.{ana}, text)) else _ = try fixture.decrypt(&.{ana}, text);
    }
}

test "the largest names and the longest value" {
    var fixture: Fixture = undefined;
    fixture.init();
    defer fixture.deinit();
    for ([_][]const u8{ "{\"a\":" ** 32 ++ "\"1\"" ++ "}" ** 32, "{\"" ++ "a" ** 1009 ++ "\": \"1\"}", "{}" }) |text| {
        _ = try fixture.decrypt(&.{ana}, try fixture.encrypt(text));
    }
    const longest = try fixture.arena().alloc(u8, stdx.crypto.cose.secret_len_max + 1);
    @memset(longest, 'a');
    var contents = try secret_file.create(fixture.arena(), &fixture.crypto, &ana);
    try contents.values.put(fixture.arena(), "a", .{ .string = longest[1..] });
    _ = try fixture.decrypt(&.{ana}, try secret_file.encrypt(fixture.arena(), &fixture.crypto, &contents, null));
    try contents.values.put(fixture.arena(), "a", .{ .string = longest });
    try std.testing.expectError(error.LongValue, secret_file.encrypt(fixture.arena(), &fixture.crypto, &contents, null));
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
