//! Writes the identity that castor uses at each provider, or why it has none, as text for a person or as JSON Lines for a
//! program. `castor apply --dry-run` and `castor adopt` write only the failures. docs/json.md lists the lines.
const std = @import("std");
const ConnectionFailure = @import("connection_failure.zig").ConnectionFailure;
const json_lines = @import("json_lines.zig");
const uikit = @import("uikit");

const Canvas = uikit.Canvas;
const Error = uikit.Error;
const Line = json_lines.Line;
const Provider = ConnectionFailure.Provider;
const VisibleText = uikit.VisibleText;

/// Call `start_provider` first for each provider, and `end` last.
pub const IdentityShow = struct {
    output: Output,
    /// Leaves out each identity that is right, and the headings of a block without a failure.
    has_only_failures: bool = false,
    /// The width of the terminal, or null for an output that a program can read. Its lines then stay whole.
    line_columns: ?usize = null,
    /// What the command did with no resource when the connection failed.
    action: []const u8 = "compared",
    provider: Provider = undefined,
    account: Account = undefined,
    has_provider_heading: bool = false,
    has_account_heading: bool = false,
    /// Whether another provider has a block already.
    has_block: bool = false,
    /// Whether the block of the provider has a line below its heading.
    has_line: bool = false,

    pub const Output = union(enum) { text: Canvas, json: *std.Io.Writer };

    pub const Account = struct {
        name: []const u8,
        id: []const u8,
        /// The length of the longest name of a region in the account.
        region_columns: usize,
    };

    const account_depth = 1;
    const region_depth = 2;
    const detail_depth = 3;
    const label_columns = "identity".len + 2;

    pub fn start_provider(show: *IdentityShow, provider: Provider) Error!void {
        show.provider = provider;
        show.has_provider_heading = false;
        show.has_line = false;
        if (!show.has_only_failures) try show.write_provider_heading();
    }

    /// Shows the credentials that castor starts with.
    pub fn first_credentials(show: *IdentityShow, source: []const u8, identity: []const u8) Error!void {
        if (show.has_only_failures) return;
        const canvas = show.text() orelse {
            var line: Line = try .start(show.output.json, "provider");
            try line.member("provider", show.provider);
            try line.member("status", @as([]const u8, "connected"));
            try line.member("source", source);
            try line.member("identity", identity);
            return line.end();
        };
        try show.start_first_credentials(canvas);
        try show.write_detail(canvas, region_depth, "source", source);
        try show.write_detail(canvas, region_depth, "identity", identity);
    }

    /// Shows why castor has no credentials to start with.
    pub fn first_failure(show: *IdentityShow, failure: ConnectionFailure) Error!void {
        const canvas = show.text() orelse return failure.write_json(show.output.json);
        try show.write_provider_heading();
        try show.start_first_credentials(canvas);
        try canvas.start_line(region_depth);
        try show.write_failure(canvas, failure);
    }

    /// Shows a provider whose identity castor does not check.
    pub fn not_supported(show: *IdentityShow) Error!void {
        const canvas = show.text() orelse {
            var line: Line = try .start(show.output.json, "provider");
            try line.member("provider", show.provider);
            try line.member("status", @as([]const u8, "not_supported"));
            return line.end();
        };
        try canvas.start_line(account_depth);
        try canvas.write(.quiet, switch (show.provider) {
            .aws => unreachable,
            .coreweave => "castor does not connect to CoreWeave yet",
            .redfish => "castor identity does not log in to a BMC. castor apply --dry-run does",
        });
        try canvas.end_line();
    }

    pub fn start_account(show: *IdentityShow, account: Account) Error!void {
        show.account = account;
        show.has_account_heading = false;
        if (!show.has_only_failures) try show.write_account_heading();
    }

    /// Shows the identity in one region of the account.
    pub fn region(show: *IdentityShow, name: []const u8, identity: []const u8) Error!void {
        if (show.has_only_failures) return;
        const canvas = show.text() orelse {
            var line: Line = try .start(show.output.json, "identity");
            try line.member("provider", show.provider);
            try line.member("account", show.account.id);
            try line.member("account_name", show.account.name);
            try line.member("region", name);
            try line.member("identity", identity);
            return line.end();
        };
        try canvas.start_line(region_depth);
        try show.write_region_name(canvas, name);
        if (canvas.has_colors()) try canvas.write(.success, "✓ ");
        try canvas.print(.plain, "{f}", .{VisibleText{ .text = identity }});
        try canvas.end_line();
    }

    /// Shows a failure of one region, or of the whole account when the failure has no region.
    pub fn account_failure(show: *IdentityShow, failure: ConnectionFailure) Error!void {
        const canvas = show.text() orelse return failure.write_json(show.output.json);
        try show.write_provider_heading();
        try show.write_account_heading();
        try canvas.start_line(region_depth);
        if (failure.region) |name| try show.write_region_name(canvas, name);
        try show.write_failure(canvas, failure);
    }

    /// Writes in how many of the regions castor has the right identity.
    pub fn end(show: *IdentityShow, ready: usize, regions: usize) Error!void {
        const canvas = show.text() orelse return if (!show.has_only_failures) show.write_json_summary(ready, regions);
        if (show.has_block) try canvas.end_line();
        if (show.has_only_failures) return show.write_nothing_done(canvas, ready, regions);
        if (regions == 0) return canvas.write(.plain, "castor checked nothing, because the files name no account of AWS\n");
        if (canvas.has_colors()) try if (ready == regions) canvas.write(.success, "✓ ") else canvas.write(.failure, "✗ ");
        try canvas.print(.name, "{d}", .{ready});
        try canvas.write(.plain, " of ");
        try canvas.print(.name, "{d}", .{regions});
        try canvas.write(.plain, if (regions == 1) " region is ready" else " regions are ready");
        try canvas.end_line();
    }

    fn write_nothing_done(show: *const IdentityShow, canvas: Canvas, ready: usize, regions: usize) Error!void {
        if (canvas.has_colors()) try canvas.write(.failure, "✗ ");
        const failed = regions - ready;
        // A failure can also come after castor checked all the regions.
        if (failed == 0) return canvas.print(.plain, "castor {s} nothing\n", .{show.action});
        try canvas.print(.plain, "castor {s} nothing, because {d} of {d} {s} not ready\n", .{ show.action, failed, regions, if (regions == 1) "region is" else if (failed == 1) "regions is" else "regions are" });
    }

    fn write_json_summary(show: *const IdentityShow, ready: usize, regions: usize) Error!void {
        var line: Line = try .start(show.output.json, "summary");
        try line.member("ready", ready);
        try line.member("failed", regions - ready);
        try line.end();
    }

    fn text(show: *const IdentityShow) ?Canvas {
        return if (show.output == .text) show.output.text else null;
    }

    fn write_provider_heading(show: *IdentityShow) Error!void {
        const canvas = show.text() orelse return;
        if (show.has_provider_heading) return;
        if (show.has_block) try canvas.end_line();
        show.has_provider_heading = true;
        show.has_block = true;
        try canvas.write(.name, show.provider.title());
        try canvas.end_line();
    }

    fn write_account_heading(show: *IdentityShow) Error!void {
        const canvas = show.text() orelse return;
        if (show.has_account_heading) return;
        show.has_account_heading = true;
        if (show.has_line) try canvas.end_line();
        show.has_line = true;
        try canvas.start_line(account_depth);
        try canvas.print(.name, "{f}", .{VisibleText{ .text = show.account.name }});
        try canvas.print(.quiet, " {f}", .{VisibleText{ .text = show.account.id }});
        try canvas.end_line();
    }

    fn start_first_credentials(show: *IdentityShow, canvas: Canvas) Error!void {
        show.has_line = true;
        try canvas.start_line(account_depth);
        try canvas.write(.name, "first credentials");
        try canvas.end_line();
    }

    fn write_region_name(show: *const IdentityShow, canvas: Canvas, name: []const u8) Error!void {
        try canvas.print(.place, "{f}", .{VisibleText{ .text = name }});
        try canvas.terminal.writer.splatByteAll(' ', show.account.region_columns -| name.len + 2);
    }

    /// The first line starts where the canvas is.
    fn write_failure(show: *const IdentityShow, canvas: Canvas, failure: ConnectionFailure) Error!void {
        try canvas.print(.failure, "✗ {s}", .{failure.headline});
        try canvas.end_line();
        // The block of the first credentials of `castor identity` has the source already.
        if (show.has_only_failures or failure.account == null) try show.write_fact(canvas, "source", failure.source);
        try show.write_fact(canvas, "file", failure.source_file);
        try show.write_fact(canvas, "profile", failure.profile);
        try show.write_fact(canvas, "url", failure.url);
        try show.write_fact(canvas, "role", failure.role);
        try show.write_fact(canvas, "identity", failure.identity);
        if (failure.attempts) |attempts| {
            var buffer: [128]u8 = undefined;
            // The names of the operations of AWS are shorter.
            try show.write_fact(canvas, "request", std.fmt.bufPrint(&buffer, "{s}, sent {d} times", .{ failure.operation.?, attempts }) catch failure.operation.?);
        }
        try show.write_fact(canvas, "answer", failure.detail);
        try show.write_fact(canvas, "help", failure.help);
    }

    fn write_fact(show: *const IdentityShow, canvas: Canvas, label: []const u8, value: ?[]const u8) Error!void {
        if (value) |known| try show.write_detail(canvas, detail_depth, label, known);
    }

    fn write_detail(show: *const IdentityShow, canvas: Canvas, depth: usize, label: []const u8, value: []const u8) Error!void {
        try (uikit.Detail{ .label = label, .label_style = .quiet, .text = value, .label_columns = label_columns, .columns = show.line_columns }).write(canvas, depth);
    }
};

const refused: ConnectionFailure = .{
    .reason = .role_refused,
    .provider = .aws,
    .headline = "AWS does not let these credentials assume the role",
    .detail = "AccessDenied: no\x1b",
    .help = "Check the trust policy",
    .account = "333333333333",
    .account_name = "staging",
    .role = "arn:aws:iam::333333333333:role/castor",
    .source = "AWS_CONFIG_FILE",
};

const no_profile: ConnectionFailure = .{
    .reason = .no_credentials,
    .provider = .aws,
    .headline = "The file does not have the profile",
    .help = "Correct AWS_PROFILE",
    .source = "AWS_CONFIG_FILE",
    .source_file = "/work/config",
    .profile = "ci",
};

fn show_example(show: *IdentityShow) !void {
    try show.start_provider(.aws);
    try show.first_credentials("AWS_CONFIG_FILE", "arn:aws:sts::111111111111:assumed-role/ci/run-42");
    try show.start_account(.{ .name = "production", .id = "222222222222", .region_columns = "eu-central-1".len });
    try show.region("us-east-1", "arn:aws:sts::222222222222:assumed-role/castor/castor");
    try show.region("eu-central-1", "arn:aws:sts::222222222222:assumed-role/castor/castor");
    try show.start_account(.{ .name = "staging", .id = "333333333333", .region_columns = "us-east-1".len });
    try show.account_failure(refused);
    if (!show.has_only_failures) {
        try show.start_provider(.coreweave);
        try show.not_supported();
    }
    try show.end(2, 3);
}

test "the text has a block for each provider and account" {
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var show: IdentityShow = .{ .output = .{ .text = .plain(&writer) } };
    try show_example(&show);
    try std.testing.expectEqualStrings(
        \\AWS
        \\    first credentials
        \\        source    AWS_CONFIG_FILE
        \\        identity  arn:aws:sts::111111111111:assumed-role/ci/run-42
        \\
        \\    production 222222222222
        \\        us-east-1     arn:aws:sts::222222222222:assumed-role/castor/castor
        \\        eu-central-1  arn:aws:sts::222222222222:assumed-role/castor/castor
        \\
        \\    staging 333333333333
        \\        ✗ AWS does not let these credentials assume the role
        \\            role      arn:aws:iam::333333333333:role/castor
        \\            answer    AccessDenied: no\x1b
        \\            help      Check the trust policy
        \\
        \\CoreWeave
        \\    castor does not connect to CoreWeave yet
        \\
        \\2 of 3 regions are ready
        \\
    , writer.buffered());
}

test "colors add the marks, and keep the words" {
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var show: IdentityShow = .{ .output = .{ .text = .{ .terminal = .{ .writer = &writer, .mode = .escape_codes }, .joins_lines = false } } };
    try show_example(&show);
    for ([_][]const u8{
        "\x1b[1mAWS\x1b[0m\n    \x1b[1mfirst credentials\x1b[0m\n        \x1b[2msource\x1b[0m    ",
        "assumed-role/ci/run-42\n\n    \x1b[1mproduction\x1b[0m\x1b[2m 222222222222\x1b[0m\n",
        "\x1b[36mus-east-1\x1b[0m     \x1b[32m✓ \x1b[0marn:",
        "\x1b[1m\x1b[31m✗ AWS does not let",
        "\n\n\x1b[1mCoreWeave\x1b[0m\n",
        "\n\n\x1b[1m\x1b[31m✗ \x1b[0m\x1b[1m2\x1b[0m of ",
    }) |part| try std.testing.expect(std.mem.find(u8, writer.buffered(), part) != null);

    writer = .fixed(&buffer);
    show = .{ .output = show.output, .has_only_failures = true };
    try show.end(1, 2);
    try std.testing.expectEqualStrings("\x1b[1m\x1b[31m✗ \x1b[0mcastor compared nothing, because 1 of 2 regions is not ready\n", writer.buffered());
}

test "a comparison shows only the failures" {
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var show: IdentityShow = .{ .output = .{ .text = .plain(&writer) }, .has_only_failures = true };
    try show_example(&show);
    try std.testing.expectEqualStrings(
        \\AWS
        \\    staging 333333333333
        \\        ✗ AWS does not let these credentials assume the role
        \\            source    AWS_CONFIG_FILE
        \\            role      arn:aws:iam::333333333333:role/castor
        \\            answer    AccessDenied: no\x1b
        \\            help      Check the trust policy
        \\
        \\castor compared nothing, because 1 of 3 regions is not ready
        \\
    , writer.buffered());
}

test "each line of JSON names the provider" {
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var show: IdentityShow = .{ .output = .{ .json = &writer } };
    try show_example(&show);
    try std.testing.expectEqualStrings(
        \\{"type":"provider","provider":"aws","status":"connected","source":"AWS_CONFIG_FILE","identity":"arn:aws:sts::111111111111:assumed-role/ci/run-42"}
        \\{"type":"identity","provider":"aws","account":"222222222222","account_name":"production","region":"us-east-1","identity":"arn:aws:sts::222222222222:assumed-role/castor/castor"}
        \\{"type":"identity","provider":"aws","account":"222222222222","account_name":"production","region":"eu-central-1","identity":"arn:aws:sts::222222222222:assumed-role/castor/castor"}
        \\{"type":"error","kind":"connection","reason":"role_refused","provider":"aws","message":"AWS does not let these credentials assume the role","detail":"AccessDenied: no\u001b","account":"333333333333","account_name":"staging","role":"arn:aws:iam::333333333333:role/castor","source":"AWS_CONFIG_FILE","help":"Check the trust policy"}
        \\{"type":"provider","provider":"coreweave","status":"not_supported"}
        \\{"type":"summary","ready":2,"failed":1}
        \\
    , writer.buffered());
    // A program sees from the error that castor compared nothing.
    writer = .fixed(&buffer);
    show = .{ .output = .{ .json = &writer }, .has_only_failures = true };
    try show_example(&show);
    try std.testing.expectEqual(1, std.mem.countScalar(u8, writer.buffered(), '\n'));
}

test "a failure of the first credentials in a narrow terminal" {
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var show: IdentityShow = .{ .output = .{ .text = .plain(&writer) }, .line_columns = 40 };
    var failure = no_profile;
    failure.help = "Correct AWS_PROFILE, or add\nthe profile";
    try show.start_provider(.aws);
    try show.first_failure(failure);
    try show.end(0, 1);
    try std.testing.expectEqualStrings(
        \\AWS
        \\    first credentials
        \\        ✗ The file does not have the profile
        \\            source    AWS_CONFIG_FILE
        \\            file      /work/config
        \\            profile   ci
        \\            help      Correct
        \\                      AWS_PROFILE, or
        \\                      add
        \\                      the profile
        \\
        \\0 of 1 region is ready
        \\
    , writer.buffered());
}

test "a file without an account" {
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var show: IdentityShow = .{ .output = .{ .text = .plain(&writer) } };
    try show.end(0, 0);
    try std.testing.expectEqualStrings("castor checked nothing, because the files name no account of AWS\n", writer.buffered());
}

test "a request that failed each time" {
    var buffer: [1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var show: IdentityShow = .{ .output = .{ .text = .plain(&writer) }, .has_only_failures = true };
    try show.start_provider(.aws);
    try show.start_account(.{ .name = "staging", .id = "333333333333", .region_columns = 0 });
    try show.account_failure(.{
        .reason = .throttled,
        .provider = .aws,
        .headline = "The account sent too many requests to AWS",
        .detail = "RequestLimitExceeded: Request limit exceeded.",
        .help = "Run castor again later",
        .account = "333333333333",
        .region = "us-east-1",
        .operation = "DescribeInstanceAttribute",
        .attempts = 5,
    });
    try std.testing.expectEqualStrings(
        \\AWS
        \\    staging 333333333333
        \\        us-east-1  ✗ The account sent too many requests to AWS
        \\            request   DescribeInstanceAttribute, sent 5 times
        \\            answer    RequestLimitExceeded: Request limit exceeded.
        \\            help      Run castor again later
        \\
    , writer.buffered());
}
