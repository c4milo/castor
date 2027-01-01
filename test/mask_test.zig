//! What castor prints for a text that a file gives to `mask`, and what it refuses.
const std = @import("std");
const castor = @import("castor");
const support = @import("mistake_support.zig");

const expect_failure = support.expect_failure;
const expect_parts = support.expect_parts;
const expect_success = support.expect_success;

/// The text that no output can have.
const secret = "hunter2";
const masked = "mask('" ++ secret ++ "')";

const preamble =
    \\production = aws.account(name = "production", id = "222222222222")
    \\virginia = aws.region(account = production, name = "us-east-1")
    \\vpc = aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
    \\group = aws.security_group(name = "web", vpc = vpc, description = "web", ingress = [], egress = [])
    \\
;

fn template_with(comptime user_data: []const u8) []const u8 {
    return "aws.launch_template(name = 'web', region = virginia, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [group], user_data = " ++ user_data ++ ")\n";
}

fn deployment_with(comptime engine_env: []const u8) []const u8 {
    return "coreweave.inference_deployment(name = 'llama', gateways = [coreweave.inference_gateway(name = 'main', zones = ['US-EAST-04A'], auth = InferenceGatewayAuth(coreweave = InferenceCoreweaveAuth()), routing = InferenceGatewayRouting(path_based = InferencePathBasedRouting()))], " ++
        "resources = InferenceResources(instance_type = 'gb200-4x', gpu_count = 4), model = InferenceModel(name = 'llama', bucket = coreweave.object_storage_bucket(name = 'files', zone = 'US-EAST-04A'), path = 'llama'), autoscaling = InferenceAutoscaling(min = 1, max = 1), " ++
        "runtime = InferenceRuntime(engine = 'vllm', engine_env = " ++ engine_env ++ "))\n";
}

const Format = enum { text, json };

/// What `castor show` prints for the source, also when it has a mistake.
fn show(arena: std.mem.Allocator, source: []const u8, format: Format) ![]const u8 {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    const whole = try std.mem.concat(arena, u8, &.{ preamble, source });
    var output: std.Io.Writer.Allocating = .init(arena);
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    if (configuration.run("a.star", whole)) |_| switch (format) {
        .text => try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color }),
        .json => try json.show_all(&configuration),
    } else |_| {
        const report: castor.FailureReport = .{ .failure = &configuration.evaluator.failure, .sources = &.{whole}, .mistake = configuration.mistake() };
        switch (format) {
            .text => try report.write(arena, .plain(&output.writer), 80),
            .json => try json.show_failure(report, arena),
        }
    }
    return output.written();
}

fn expect_shown(source: []const u8, format: Format, expected: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const output = try show(arena.allocator(), source, format);
    if (std.mem.find(u8, output, expected) != null) return;
    std.debug.print("{s}\nhas no: {s}\n", .{ output, expected });
    return error.TestUnexpectedResult;
}

test "castor show prints (masked) without quotes" {
    try expect_shown(template_with(masked), .text, "    user_data       = (masked)\n");
    // A plain string with the same text has quotes.
    try expect_shown(template_with("'(masked)'"), .text, "    user_data       = \"(masked)\"\n");
    try expect_shown(deployment_with("{'A': " ++ masked ++ ", 'B': 'b'}"), .text, "{\"A\": (masked), \"B\": \"b\"}");
}

test "castor show --json writes an object" {
    try expect_shown(template_with(masked), .json, "\"user_data\":{\"masked\":true}");
    try expect_shown(template_with("'(masked)'"), .json, "\"user_data\":\"(masked)\"");
    try expect_shown(deployment_with("{'A': " ++ masked ++ ", 'B': 'b'}"), .json, "\"engine_env\":{\"A\":{\"masked\":true},\"B\":\"b\"}");
}

test "no output has the text" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    inline for (.{
        template_with(masked),
        template_with("mask('" ++ secret ++ "' * 3000)"),
        template_with("mask('# cloud-config\\n" ++ secret ++ "')"),
        template_with("mask(\"\"\" #!/bin/sh\n" ++ secret ++ "\n\"\"\")"),
        template_with("'a' + " ++ masked),
        template_with("mask(\"it\"s " ++ secret ++ "\")"),
        template_with("mask(\"\"\"#!/bin/sh\necho ) " ++ secret ++ "\"\")"),
        deployment_with("{'A': " ++ masked ++ "}"),
        deployment_with("{'A': mask('\\xff" ++ secret ++ "'[1:])}"),
        // The start of the second call is on the line of a broken one.
        "x = ['use mask(...), not str', mask(\"\"\"\n" ++ secret ++ "\"\"\" + 1)]",
        "x = [mask('a' # it's old\n), mask('''\n" ++ secret ++ "''' + 1)]",
        "x = (mask # c\n('" ++ secret ++ "') + 'a')",
        // A text without quotes is a name.
        "x = mask(" ++ secret ++ ")",
        "x = mask('a' + " ++ secret ++ ")",
        "x = mask('a'." ++ secret ++ ")",
        "x = mask(text = 'a', " ++ secret ++ " = 1)",
        "x = mask('a')" ++ secret ++ "')",
        "x = mask(" ++ secret ++ "')",
        "x = mask(lambda: " ++ secret ++ ")",
        "x = mask(a-" ++ secret ++ ")",
        "x = mask(a/" ++ secret ++ "-b)",
        "x = mask(Bearer " ++ secret ++ ")",
        "x = mask(1 " ++ secret ++ ")",
        "x = mask(" ++ secret ++ "=)",
        "x = mask(" ++ secret ++ "==)",
        "x = mask(" ++ secret ++ "-)",
        "x = mask(" ++ secret ++ "]",
        "x = mask(http://a:" ++ secret ++ "@b)",
        // Each mistake has its own lines.
        "x = mask(cloud_config(" ++ secret ++ " = 1, b = 2))",
        "x = mask(cloud_config(b = 2, " ++ secret ++ " = 1))",
        // The messages of alondra have a part of the text.
        "x = mask('TOKEN=${" ++ secret ++ "}'.format(host = 'a'))",
        "x = mask('{0:" ++ secret ++ "}'.format(1))",
        "x = mask('%(" ++ secret ++ ")s' % {'a': 1})",
        "x = mask({'a': 'b'}['" ++ secret ++ "'])",
        "x = mask(str(int('" ++ secret ++ "')))",
        "def f(x: str) -> str:\n    return x.format(host = 'a')\nx = mask(f('{" ++ secret ++ "}'))",
        // The text has the words of a message that castor prints.
        "x = mask(str(int('" ++ secret ++ ": got : for parameter x')))",
        "x = mask('%(" ++ secret ++ ": for parameter x: got y)s' % {'a': 1})",
        "x = mask(**{'" ++ secret ++ "': 'a'})",
        "x = mask(cidr_address(cidr_block = '" ++ secret ++ "', index = 1))",
        // The messages of `cloud_config` have the wrong value.
        "x = mask(cloud_config(write_files = [cloud_init.WriteFile(path = '" ++ secret ++ "', content = 'a')]))",
        "x = mask(cloud_config(write_files = [cloud_init.WriteFile(path = '/a', permissions = '" ++ secret ++ "')]))",
        "x = mask(cloud_config(yum_repos = {'" ++ secret ++ "': {'baseurl': 1}}))",
        "x = cloud_config(hostname = " ++ masked ++ ")",
        "x = cloud_config(autoinstall = {'a': " ++ masked ++ "})",
        // alondra finds the wrong enum value before the run.
        "x = mask(str(aws.volume(name = 'a', region = virginia, availability_zone = 'us-east-1a', size = 1, volume_type = '" ++ secret ++ "')))",
        "aws.vpc(name = " ++ masked ++ ", region = virginia, cidr_block = '10.1.0.0/16')",
        "aws.secrets_manager_secret(name = 'a', region = virginia, secret_string = " ++ masked ++ ")",
        "fail(" ++ masked ++ ", str(" ++ masked ++ "), repr([" ++ masked ++ "]))",
        "x = '%s' % [" ++ masked ++ "]",
        "x = '{}'.format(" ++ masked ++ ")",
        "x = ''.join([" ++ masked ++ "])",
        "x = {" ++ masked ++ ": 1}['a']",
        "x = " ++ masked ++ "." ++ "strip()",
        "x = [][" ++ masked ++ "]",
        "def f(x: int) -> int:\n    return x\nf(" ++ masked ++ ")",
    }) |source| {
        for (std.enums.values(Format)) |format| {
            const output = try show(arena.allocator(), source, format);
            if (std.mem.find(u8, output, secret) == null) continue;
            std.debug.print("{s}\nfor: {s}\n", .{ output, source });
            return error.TestUnexpectedResult;
        }
    }
}

test "the words of Starlark for a masked value" {
    try expect_shown("fail(" ++ masked ++ ", str(" ++ masked ++ "), repr([" ++ masked ++ "]))", .json, "\"message\":\"fail: <Masked> <Masked> [<Masked>]\"");
    // Two masks of one text are not equal, so a file cannot compare one with a guess.
    try expect_success("x = 1 // (0 if " ++ masked ++ " == " ++ masked ++ " else 1)");
}

test "a masked value in another text" {
    const parts: support.Parts = .{ .headline = "A masked value cannot be a part of another text", .help = "Make the whole text first, and then mask it, as in mask(\"TOKEN=\" + token)" };
    inline for (.{ "'a' + " ++ masked, masked ++ " + 'a'", "'%s' % " ++ masked, "'%s' % (" ++ masked ++ ",)", "'{}'.format(" ++ masked ++ ")", "'{a}'.format(a = [" ++ masked ++ "])" }) |expression| {
        try expect_parts("x = " ++ expression, parts);
    }
    try expect_parts("def f(x: typing.Any) -> typing.Any:\n    return 'a' + x\nf(" ++ masked ++ ")", parts);
    try expect_parts("def f(x: typing.Any) -> typing.Any:\n    return ''.join(x)\nf([" ++ masked ++ "])", parts);
    try expect_parts("x = " ++ masked ++ ".strip()", .{ .headline = "A file cannot read a masked value", .help = "Use the text before you mask it" });
    inline for (.{ masked ++ "[0]", masked ++ " < " ++ masked, "'a' in " ++ masked }) |expression| {
        try expect_parts("x = " ++ expression, .{ .headline = "A file cannot read a masked value", .help = "Use the text before you mask it" });
    }
    // Another mistake with the same operator keeps its message.
    try expect_failure("x = 'a' + 1", "unknown binary op: str + int");
}

test "only some arguments take a masked value" {
    const help = "Only user_data and the values of engine_env take a masked value";
    try expect_parts("aws.vpc(name = " ++ masked ++ ", region = virginia, cidr_block = '10.1.0.0/16')", .{ .headline = "name has the wrong type", .note = "got Masked, want str", .help = help });
    try expect_parts("aws.vpc(name = 'x', region = virginia, cidr_block = '10.1.0.0/16', tags = {'a': " ++ masked ++ "})", .{ .headline = "A value has the wrong type", .note = "got Masked, want str", .help = help });
    try expect_failure("aws.secrets_manager_secret(name = 'a', region = virginia, secret_string = " ++ masked ++ ")", "aws.secrets_manager_secret: for parameter secret_string: got Masked, want Secret | None");
    try expect_failure("aws.db_instance(master_user_password = " ++ masked ++ ")", "aws.db_instance: unexpected keyword argument master_user_password");
}

test "the help for a masked value in the wrong place" {
    try expect_parts("x = cidr_address(cidr_block = " ++ masked ++ ", index = 1)", .{ .headline = "cidr_block has the wrong type", .note = "got Masked, want str", .help = "Only user_data and the values of engine_env take a masked value" });
    try expect_parts("x = redfish.service(name = 'web-1', url = " ++ masked ++ ", username = 'a', password = 'b')", .{ .headline = "url has the wrong type", .note = "got Masked, want str", .help = "Only user_data and the values of engine_env take a masked value" });
    try expect_parts("x = linux_kernel(version = " ++ masked ++ ")", .{ .headline = "version has the wrong type", .note = "got Masked, want str | None", .help = "Only user_data and the values of engine_env take a masked value" });
    try expect_parts("x = ''.join([" ++ masked ++ "])", .{ .headline = "An element has the wrong type", .note = "got Masked, want str", .help = "Only user_data and the values of engine_env take a masked value. Make the whole text first, and then mask it, as in mask(cloud_config(...))" });
    try expect_parts("x = mask(" ++ masked ++ ")", .{ .headline = "text has the wrong type", .note = "got Masked, want str", .help = "The text is masked already. Call mask once" });
    // The position is the parenthesis of `mask`, but the mistake is not in its text.
    try expect_parts("x: str = " ++ masked, .{ .headline = "x has the wrong type", .note = "got Masked, want str", .help = "Only user_data and the values of engine_env take a masked value" });
    try expect_parts("x = len(" ++ masked ++ ")", .{ .headline = "1 has the wrong type", .note = "got Masked, want str | bytes | typing.Iterable", .help = "Use the text before you mask it" });
    try expect_parts("def make(user_data: str) -> None:\n    pass\nmake(" ++ masked ++ ")", .{ .headline = "user_data has the wrong type", .note = "got Masked, want str", .help = "A function of your own that passes on a masked value needs the type str | Masked" });
    try expect_success("def make(user_data: str | Masked) -> None:\n    pass\nmake(" ++ masked ++ ")\nmake('a')");
}

test "cloud_config writes a plain text, so it refuses a masked value" {
    const help = "Only user_data and the values of engine_env take a masked value. For cloud_config, mask its result, as in mask(cloud_config(...))";
    try expect_shown(template_with("mask(cloud_config(hostname = '" ++ secret ++ "'))"), .text, "    user_data       = (masked)\n");
    try expect_parts("x = cloud_config(hostname = " ++ masked ++ ")", .{ .headline = "hostname has the wrong type", .note = "got Masked, want str | None", .help = help });
    try expect_parts("x = cloud_init.WriteFile(path = '/a', content = " ++ masked ++ ")", .{ .headline = "content has the wrong type", .note = "got Masked, want str | None", .help = help });
    try expect_failure("x = cloud_config(autoinstall = {'a': " ++ masked ++ "})", "cloud_config: for parameter autoinstall.a: the value has the type Masked, and it can be only None, a bool, an int, a float, a str, a list, a tuple or a dict");
    try expect_failure(template_with("cloud_config(runcmd = [str(" ++ masked ++ ")])"), "aws.launch_template: for parameter user_data: the text has <Masked> in place of a masked value");
    // A record that is not of `cloud_init`.
    try expect_parts("x = Ingress(description = " ++ masked ++ ")", .{ .headline = "description has the wrong type", .note = "got Masked, want str | None", .help = "Only user_data and the values of engine_env take a masked value" });
    // castor still refuses a secret.
    try expect_failure("x = mask(cloud_config(password = 'a'))", "cloud_config: for parameter password: it holds a secret, and other people can read user data. Use ssh_authorized_keys");
}

test "a mistake in the text of mask" {
    const hidden: support.Parts = .{ .headline = "The text in mask() has a mistake", .help = "The message can have a part of the text, so castor does not print it. Put quotes around the text, and check the names of variables, functions and arguments. mask() takes one argument, text" };
    try expect_parts("x = mask('{a}'.format(b = 1))", hidden);
    try expect_shown("x = mask('{a}'.format(b = 1))", .json, "\"message\":\"a mistake in the text of mask, and castor does not print its message\"");
    // The message has only types, or what the file gave to `fail`.
    try expect_parts("def f(x: typing.Any) -> typing.Any:\n    return x\ny = mask('a' + f(1))", .{ .headline = "Unknown binary op: string + int" });
    try expect_parts("x = mask('a' + 1)", .{ .headline = "Unknown binary op: str + int" });
    try expect_parts("x = mask('a' 1)", .{ .headline = "Got int literal, want ')'", .help = "Check that the text in mask() has a quote at each end, a + between two strings, and a parenthesis after it" });
    try expect_parts("x = mask('a', 'b')", .{ .headline = "Got 2 arguments, want at most 1" });
    try expect_parts("x = mask('a' * 300000000)", .{ .headline = "The heap of 268435456 bytes is full" });
    try expect_parts("x = mask(token)", hidden);
    try expect_shown("x = mask(token)", .json, "\"message\":\"a mistake in the text of mask, and castor does not print its message\"");
    try expect_parts("def f() -> str:\n    fail('no host')\nx = mask(f())", .{ .headline = "no host" });
}

test "a mistake below more calls than alondra keeps" {
    const value = "'{Host}'";
    comptime var functions: []const u8 = "def f0(x: str) -> str:\n    return x.format()\n";
    inline for (1..40) |index| functions = functions ++ std.fmt.comptimePrint("def f{d}(x: str) -> str:\n    return f{d}(x)\n", .{ index, index - 1 });
    try expect_parts(functions ++ "x = mask(f39(" ++ value ++ "))", .{ .headline = "The text in mask() has a mistake", .help = "The message can have a part of the text, so castor does not print it. Put quotes around the text, and check the names of variables, functions and arguments. mask() takes one argument, text" });
    // A file without a call of `mask` keeps its message.
    try expect_shown(functions ++ "x = f39(" ++ value ++ ")", .text, "eyword Host not found");
}

test "the name of the type in place of the text" {
    const parts: support.Parts = .{ .headline = "The text has <Masked> in place of a masked value", .help = "Make the whole text first, and then mask it, as in mask(\"TOKEN=\" + token)" };
    inline for (.{ "'a' + str(" ++ masked ++ ")", "repr([" ++ masked ++ "])", "mask(str(" ++ masked ++ "))" }) |text| {
        try expect_parts("aws.launch_template(name = 'web', region = virginia, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [group], user_data = " ++ text ++ ")", parts);
    }
    try expect_failure(deployment_with("{'A': str(" ++ masked ++ ")}"), "coreweave.inference_deployment: for parameter runtime.engine_env.A: the text has <Masked> in place of a masked value");
}

test "the wrong type for an argument that takes a masked value" {
    try expect_failure(template_with("1"), "aws.launch_template: for parameter user_data: got int, want str | Masked | None");
    // castor finds it before the run, so also in a function that nothing calls.
    try expect_failure(comptime "def f() -> None:\n    " ++ template_with("1"), "aws.launch_template: for parameter user_data: got int, want str | Masked | None");
    try expect_parts(template_with("vpc"), .{ .headline = "user_data has the wrong type", .note = "got Vpc, want str | Masked | None" });
    try expect_parts(deployment_with("{'A': 1}"), .{ .headline = "A value has the wrong type", .note = "got int, want str | Masked" });
    try expect_success(template_with("None"));
}

test "the checks of a masked text" {
    try expect_success(template_with("mask('a' * 16384)"));
    try expect_failure(template_with("mask('a' * 16385)"), "aws.launch_template: for parameter user_data: 16385 bytes are more than 16384");
    try expect_failure(template_with("mask(' #!/bin/sh')"), "aws.launch_template: for parameter user_data: the text has white space or a line break before \"#!\", so Linux cannot run the script. Start the text with \"#!\", directly after the opening quotes");
    try expect_failure(deployment_with("{'A': mask('é'[1:])}"), "coreweave.inference_deployment: for parameter runtime.engine_env: the value of A is not UTF-8");
}

test "the arguments of mask" {
    try expect_success("x = mask('')\ny = mask(text = 'a')\ndef f(x: Masked) -> Masked:\n    return x\nf(y)");
    try expect_failure("x = mask(1)", "mask: for parameter text: got int, want str");
    try expect_failure("x = mask()", "mask: missing argument for text");
    try expect_success("x = [mask('a') for i in range(65536)]");
    try expect_failure("x = [mask('a') for i in range(65537)]", "mask: the files mask more than 65536 texts");
}
