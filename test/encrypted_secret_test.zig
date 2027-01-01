//! `encrypted_secret` with a reader that needs no files: the message for each mistake, and what `castor show` prints.
//! secrets_test.sh has the mistakes in real files.
const std = @import("std");
const castor = @import("castor");

const gpa = std.testing.allocator;
const preamble =
    \\virginia = aws.region(account = aws.account(name = "production", id = "222222222222"), name = "us-east-1")
    \\
;
const right = declare("encrypted_secret(file = 'secrets.json', names = ['payment', 'api key'])");

/// Only `secrets.json` exists, and it has no value with the name `none`.
fn check(_: ?*anyopaque, reference: castor.SecretReference) ?castor.SecretReader.Refusal {
    if (!std.mem.eql(u8, reference.file, "secrets.json")) return .{ .parameter = .file, .reason = "there is no such file", .help = "Make one" };
    for (reference.names) |name| if (std.mem.eql(u8, name, "none")) return .{ .parameter = .names, .reason = "the file has no such value" };
    return null;
}

const reader: castor.SecretReader = .{ .context = null, .check = check };

/// A secret of AWS whose value is this Starlark expression.
inline fn declare(comptime value: []const u8) []const u8 {
    return comptime "aws.secrets_manager_secret(name = 'payment', region = virginia, secret_string = " ++ value ++ ")";
}

fn start(configuration: *castor.Configuration, secret_reader: ?castor.SecretReader) !void {
    try configuration.init(gpa, .{ .secret_reader = secret_reader, .needs_project = false });
}

fn expect_failure(comptime source: []const u8, secret_reader: ?castor.SecretReader, expected: []const u8) !void {
    var configuration: castor.Configuration = undefined;
    try start(&configuration, secret_reader);
    defer configuration.deinit(gpa);
    if (configuration.run("a.star", preamble ++ source)) |_| {
        std.debug.print("no failure for: {s}\n", .{source});
        return error.TestExpectedFailure;
    } else |_| {}
    try std.testing.expectEqualStrings(expected, configuration.evaluator.failure.message());
}

test "the mistakes in a reference to a secret" {
    inline for ([_][2][]const u8{
        .{ "encrypted_secret(file = 'none.json', names = ['a'])", "encrypted_secret: for parameter file: there is no such file" },
        .{ "encrypted_secret(file = 'secrets.json', names = ['none'])", "encrypted_secret: for parameter names: the file has no such value" },
        .{ "encrypted_secret(file = 'secrets.json', names = [])", "encrypted_secret: for parameter names: write the names that lead to the value, such as [\"database\", \"password\"]" },
        .{ "encrypted_secret(file = '', names = ['a'])", "encrypted_secret: for parameter file: the text is empty" },
        .{ "encrypted_secret(file = 'a' * 1025, names = ['a'])", "encrypted_secret: for parameter file: the text has 1025 characters, and the limit is 1024" },
        .{ "encrypted_secret(file = 'secrets.json', names = ['a', ''])", "encrypted_secret: for parameter names[1]: the text is empty" },
        .{ "encrypted_secret(file = 'secrets.json', names = ['a' * 1025])", "encrypted_secret: for parameter names[0]: the text has 1025 characters, and the limit is 1024" },
        .{ "encrypted_secret(file = 'secrets.json', names = ['a'] * 33)", "encrypted_secret: for parameter names: 33 elements are more than 32" },
        .{ "[encrypted_secret(file = 'secrets.json', names = ['a']) for i in range(4097)]", "encrypted_secret: the files name more than 4096 secrets" },
    }) |case| try expect_failure(case[0], reader, case[1]);
    try expect_failure(right, null, "encrypted_secret: this program cannot read a file of secrets");
}

test "only an encrypted value can be the value of a secret, and no text can have it" {
    inline for ([_][2][]const u8{
        .{ declare("'hunter2'"), "aws.secrets_manager_secret: for parameter secret_string: got str, want Secret | None" },
        .{ "print('%s' % encrypted_secret(file = 'secrets.json', names = ['a']))", "cannot format a value of type Secret" },
        .{ "fail(str(encrypted_secret(file = 'secrets.json', names = ['a'])))", "fail: <Secret>" },
        .{
            "vpc = aws.vpc(name = 'n', region = virginia, cidr_block = '10.0.0.0/16')\ngroup = aws.security_group(name = 'web', description = 'Web', vpc = vpc, ingress = [], egress = [])\n" ++
                "aws.launch_template(name = 'web', region = virginia, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [group], user_data = str(encrypted_secret(file = 'secrets.json', names = ['a'])))",
            "aws.launch_template: for parameter user_data: the text has <Secret> in place of an encrypted value",
        },
    }) |case| try expect_failure(case[0], reader, case[1]);
}

test "a text can have <Secret> in it when the file names no secret" {
    var configuration: castor.Configuration = undefined;
    try start(&configuration, reader);
    defer configuration.deinit(gpa);
    try configuration.run("a.star", preamble ++ "vpc = aws.vpc(name = 'n', region = virginia, cidr_block = '10.0.0.0/16')\ngroup = aws.security_group(name = 'web', description = 'Web', vpc = vpc, ingress = [], egress = [])\n" ++
        "aws.launch_template(name = 'web', region = virginia, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [group], user_data = '<Config><Secret>from-ssm</Secret></Config>')");
}

test "the place and the help of a refused file" {
    const source = preamble ++ declare("encrypted_secret(file = 'none.json', names = ['a'])");
    var configuration: castor.Configuration = undefined;
    try start(&configuration, reader);
    defer configuration.deinit(gpa);
    try std.testing.expectError(error.Failed, configuration.run("a.star", source));
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const report: castor.FailureReport = .{ .failure = &configuration.evaluator.failure, .sources = &.{source}, .mistake = configuration.mistake() };
    const parts = (try report.find_mistakes(arena.allocator()))[0].parts;
    try std.testing.expectEqualStrings("Make one", parts.help.?);
}

test "the output has the place of a secret" {
    var configuration: castor.Configuration = undefined;
    try start(&configuration, reader);
    defer configuration.deinit(gpa);
    // A run that starts again keeps no secret of the run before.
    try configuration.run("a.star", preamble ++ "encrypted_secret(file = 'secrets.json', names = ['old'])");
    configuration.reset();
    try configuration.run("a.star", preamble ++ right);
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try std.testing.expectEqualStrings(
        \\aws.secrets_manager_secret "payment"  # a.star:2
        \\    region        = aws.region "us-east-1" in aws.account "production" (222222222222)
        \\    secret_string = encrypted_secret(file = "secrets.json", names = ["payment", "api key"])
        \\
        \\1 resource
        \\
    , output.written());
    output.clearRetainingCapacity();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "" };
    try json.show_all(&configuration);
    try std.testing.expectStringEndsWith(output.written(),
        \\"secret_string":{"secret":"encrypted_secret","file":"secrets.json","names":["payment","api key"]}}}
        \\{"type":"summary","resources":1,"images":0,"data_sources":0,"unchecked":0}
        \\
    );
}
