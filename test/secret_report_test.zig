//! What castor prints for a plain text in the place of a `Secret`. No output has the text, and the help says what to do.
const std = @import("std");
const castor = @import("castor");

const gpa = std.testing.allocator;
const preamble =
    \\virginia = aws.region(account = aws.account(name = "production", id = "222222222222"), name = "us-east-1")
    \\
;

/// Runs the source after another line. Returns what a person reads, in lines of 200 columns.
fn report(arena: std.mem.Allocator, source: []const u8) ![]const u8 {
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    const whole = try std.mem.concat(arena, u8, &.{ preamble, source });
    try std.testing.expectError(error.Failed, configuration.run("a.star", whole));
    var output: std.Io.Writer.Allocating = .init(arena);
    const failure_report: castor.FailureReport = .{ .failure = &configuration.evaluator.failure, .sources = &.{whole}, .mistake = configuration.mistake() };
    try failure_report.write(arena, .plain(&output.writer), 200);
    return std.mem.trim(u8, output.written(), "\n");
}

test "a plain text in the place of a secret" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try std.testing.expectEqualStrings(
        \\  ✗ secret_string has the wrong type
        \\
        \\    a.star:5:21  aws.secrets_manager_secret "web"
        \\
        \\    2 │ aws.secrets_manager_secret(
        \\    3 │     name = "web",
        \\    4 │     region = virginia,
        \\    5 │     secret_string = "*******",
        \\      │                     ^^^^^^^^^ got str, want Secret | None
        \\
        \\    help  Put the value in an encrypted file, and give encrypted_secret(...)
    , try report(arena.allocator(),
        \\aws.secrets_manager_secret(
        \\    name = "web",
        \\    region = virginia,
        \\    secret_string = "hunter2",
        \\)
    ));
}

test "no output has a plain text in the place of a secret" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for ([_][]const u8{
        "redfish.service(name = 'a', url = 'https://a', username = 'root', password = 'hunter2')",
        // The lines of each other mistake in the call have the text too.
        "aws.secrets_manager_secret(\n    name = 5,\n    secret_string = 'hunter2',\n    region = 5,\n    wrong = 5,\n)",
        "aws.secrets_manager_secret(name = 'web', secret_string = 'hunter2')",
        "aws.secrets_manager_secret(name = 'web', region = virginia, secret_string = ('a' # hunter2\n  + '''b\nhunter2''').strip())",
        "aws.secrets_manager_secret(name = 'web', region = virginia, secret_string = {'hunter2': [b'hunter2']})",
        "aws.secrets_manager_secret(name = 'web', region = virginia, secret_string = mask('hunter2'))",
        // alondra does not find the argument in these calls.
        "make = aws.secrets_manager_secret\nmake(name = 'web', region = virginia, secret_string = 'hunter2')",
        "aws.secrets_manager_secret(**{'name': 'web', 'region': virginia, 'secret_string': 'hunter2'})",
        "def f(make: typing.Any) -> None:\n    make(**{'name': 'web', 'region': virginia, 'secret_string': 'hunter2'})\nf(aws.secrets_manager_secret)",
        // alondra reports another mistake, or cuts the message before the type.
        "def f(aws: typing.Any) -> None:\n    aws.secrets_manager_secret(\n        secret_string = 'hunter2',\n        name = 5,\n        region = virginia,\n    )\nf(aws)",
        "def f(make: typing.Any) -> None:\n    make(region = virginia, secret_string = 'hunter2')\nf(aws.secrets_manager_secret)",
        "aws.secrets_manager_secret(name = 'web', region = virginia, secret_string = 'hunter2' + 5)",
        "aws.secrets_manager_secret(name = 'web', region = virginia, secret_string = ('hunter2'" ++ ", 1" ** 250 ++ "))",
        "f(" ++ "\n'a' + 5," ** 64 ++ "\n'a' + 5, aws.secrets_manager_secret(name = 5, secret_string = 'hunter2'))",
        // castor has not checked the types yet.
        "aws.secrets_manager_secret(secret_string = 'hunter2', region = nothing)",
        "aws.secrets_manager_secret(secret_string = 'hunter2' 5)",
        "aws.secrets_manager_secret(secret_string = encrypted_secret('hunter2'))",
        "aws.secrets_manager_secret(secret_string # the key\n  = 'hunter2' + 5)",
        // The types of a file can name `Secret` too.
        "x: Secret = 'hunter2'",
        "def f() -> Secret:\n    return 'hunter2'",
        "def f(secret: Secret = 'hunter2') -> None:\n    pass",
        "def f(size: int, secrets: list[Secret]) -> None:\n    pass\nf('a', ['hunter2', 'hunter2'])",
    }) |source| {
        const text = try report(arena.allocator(), source);
        errdefer std.debug.print("{s}\n", .{text});
        try std.testing.expectEqual(null, std.mem.find(u8, text, "hunter2"));
    }
}

test "a number in the place of a secret" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try report(arena.allocator(), "aws.secrets_manager_secret(name = 'web', region = virginia, secret_string = 12345678)");
    try std.testing.expect(std.mem.find(u8, text, "secret_string = ********)") != null);
}

test "the title has no name that mask hides" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try report(arena.allocator(), "aws.secrets_manager_secret(name = mask('hunter2'), region = virginia)");
    try std.testing.expectEqual(null, std.mem.find(u8, text, "hunter2"));
}

test "each other text is public, also with the name of a secret" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for ([_][2][]const u8{
        .{ "x = dict(\n    password = 'public',\n    size = 1 + 'a',\n)", "1 + 'a'" },
        .{ "api_token = 'public' + 5", "api_token = 'public' + 5" },
        .{ "aws.secrets_manager_secret(name = 'public', region = 5)", "name = 'public'" },
        .{ "aws.secrets_manager_secret(name = 5, region = 5, secret_string = encrypted_secret(file = 'public', names = ['a']))", "encrypted_secret(file = 'public', names = ['a'])" },
        .{ "aws.vpc(**{'name': 'public', 'region': 5})", "'name': 'public'" },
        // The name of a variable says where the text is.
        .{ "password = 'public'\nredfish.service(name = 'a', url = 'https://a', username = 'root', password = password)", "password = password)" },
    }) |case| {
        const text = try report(arena.allocator(), case[0]);
        errdefer std.debug.print("{s}\n", .{text});
        try std.testing.expect(std.mem.find(u8, text, case[1]) != null);
    }
}
