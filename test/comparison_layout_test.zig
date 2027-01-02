//! The layout of `castor apply --dry-run`: the blocks, the locations, and what a terminal adds.
const std = @import("std");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const expect_output = support.expect_output;
const expect_shown = support.expect_shown;
const Test = support.Test;
const testing = std.testing;

/// Each region of both accounts has no resources.
const TwoAccounts = struct {
    session: *fake.Session,

    pub fn call(client: *TwoAccounts, account: anytype, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
        const id = if (std.mem.eql(u8, account.name, "staging")) "444455556666" else "111122223333";
        try testing.expectEqualStrings(id, account.id);
        try testing.expect(std.mem.startsWith(u8, region, "us-"));
        return client.session.call_into(operation, answer);
    }
};

fn expect_parts(self: *Test, options: castor.ComparisonOptions, parts: []const []const u8) !void {
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &output.writer, .mode = .escape_codes }, options);
    for (parts) |part| {
        if (std.mem.find(u8, output.written(), part) != null) continue;
        std.debug.print("{s}\nhas no: {s}\n", .{ output.written(), part });
        return error.TestUnexpectedResult;
    }
}

test "colors add a rule, a side line and a bar, and keep the words" {
    const self = try Test.start(support.vpc_source ++
        \\aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a", map_public_ip_on_launch = True)
        \\aws.eip(name = "web", region = region)
    );
    defer self.end();
    _ = try support.make_subnet(self.client.virginia, try support.make_vpc(self.client.virginia, "10.0.0.0/16"));
    try expect_parts(self, .{}, &.{
        "\x1b[1mproduction\x1b[0m\x1b[2m 111122223333\x1b[0m",
        "\x1b[36mus-east-1\x1b[0m",
        "─\x1b[0m\n",
        "\x1b[33m~\x1b[0m",
        "\x1b[35maws.subnet\x1b[0m",
        "\x1b[33m│\x1b[0m",
        "\x1b[31mFalse\x1b[0m",
        "\x1b[32mTrue\x1b[0m",
        "\x1b[32m+\x1b[0m",
        "━",
        "\x1b[1m1\x1b[0m unchanged   ",
        "\x1b[1m1\x1b[0m new\n",
    });
}

test "a narrow terminal puts a long change and the counts on more lines" {
    const self = try Test.start(support.vpc_source ++
        \\aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a", map_public_ip_on_launch = True)
        \\aws.eip(name = "web", region = region)
    );
    defer self.end();
    _ = try support.make_subnet(self.client.virginia, try support.make_vpc(self.client.virginia, "10.0.0.0/16"));
    try expect_parts(self, .{ .columns = 30 }, &.{
        "\x1b[31mFalse\x1b[0m\x1b[2m →\x1b[0m\n",
        "\x1b[1m1\x1b[0m to change\n",
    });
}

test "a check mark says that all the resources are the same" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try expect_parts(self, .{}, &.{"\x1b[32m✓\x1b[0m \x1b[1m1\x1b[0m unchanged\n"});
    // The heading says which account and region castor compared.
    try expect_shown(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\= 1 unchanged
        \\
    );
}

test "each resource has its file and line" {
    const self = try Test.start(support.vpc_source ++
        \\table = aws.route_table(name = "public", vpc = web)
        \\gateway = aws.internet_gateway(name = "web", region = region)
        \\aws.vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
        \\aws.route(route_table = table, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
    );
    defer self.end();
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ + aws.route_table public  a.star:4
        \\ + aws.internet_gateway web  a.star:5
        \\ + aws.vpc_gateway_attachment web, web  a.star:6
        \\ + aws.route public, 0.0.0.0/0  a.star:7
        \\
        \\= 1 unchanged, + 4 new
        \\
    );
}

test "each account and region has a block" {
    const self = try Test.start(
        \\production = aws.account(name = "production", id = "111122223333")
        \\staging = aws.account(name = "staging", id = "444455556666")
        \\coreweave.object_storage_bucket(name = "files", zone = "US-EAST-04A")
        \\[aws.s3_bucket(name = stage + "-" + name, region = aws.region(account = account, name = name)) for stage, account in [("staging", staging), ("production", production)] for name in ["us-west-2", "us-east-1"]]
        \\aws.iam_oidc_provider(name = "github", account = production, url = "https://token.actions.githubusercontent.com")
    );
    defer self.end();
    var client: TwoAccounts = .{ .session = self.client.virginia };
    try self.comparison.run(&self.configuration.resources, &client);
    // The accounts and the regions are in the order in which the files name them. A resource of IAM has no region.
    try expect_shown(self,
        \\AWS › production 111122223333
        \\
        \\ · aws.iam_oidc_provider github  a.star:5
        \\
        \\AWS › production 111122223333 › us-west-2
        \\
        \\ · aws.s3_bucket production-us-west-2  a.star:4
        \\
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ · aws.s3_bucket production-us-east-1  a.star:4
        \\
        \\AWS › staging 444455556666 › us-west-2
        \\
        \\ · aws.s3_bucket staging-us-west-2  a.star:4
        \\
        \\AWS › staging 444455556666 › us-east-1
        \\
        \\ · aws.s3_bucket staging-us-east-1  a.star:4
        \\
        \\CoreWeave
        \\
        \\ · coreweave.object_storage_bucket files  a.star:3
        \\
        \\· 6 not compared
        \\
    );
}
