//! `castor adopt`: its arguments, and what it prints.
const std = @import("std");
const castor = @import("castor");
const io_module = @import("io");
const stdx = @import("stdx");

const aws_client = io_module.aws_client;
const Io = std.Io;
const limits = castor.limits;
const Reporter = @import("reporter.zig").Reporter;
const Tag = @FieldType(castor.adoption_reader.Options, "tags").Entry;

/// The arguments after `adopt`. It must not move after `parse`.
pub const Arguments = struct {
    account_id: ?[]const u8 = null,
    account_name: ?[]const u8 = null,
    is_json: bool = false,
    regions: List([]const u8) = .{},
    vpcs: List([]const u8) = .{},
    ids: List([]const u8) = .{},
    tags: List(Tag) = .{},
    /// What is wrong, after `error.Usage`, and the argument that is.
    mistake: [2][]const u8 = .{ "", "" },

    fn List(comptime Item: type) type {
        return struct {
            items: [limits.adopt_selectors_max]Item = undefined,
            len: usize = 0,

            fn slice(list: *const @This()) []const Item {
                return list.items[0..list.len];
            }
        };
    }

    const Option = enum { @"--region", @"--vpc", @"--id", @"--tag", @"--account", @"--account-name", @"--json" };

    pub fn parse(arguments: *Arguments, texts: []const []const u8) error{Usage}!void {
        var index: usize = 0;
        while (index < texts.len) : (index += 1) {
            const text = texts[index];
            if (!std.mem.startsWith(u8, text, "-")) return arguments.refuse("Unexpected argument: ", text);
            const option = std.meta.stringToEnum(Option, text) orelse return arguments.refuse("Unknown option: ", text);
            switch (option) {
                .@"--json" => arguments.is_json = true,
                else => {
                    index += 1;
                    if (index == texts.len or std.mem.startsWith(u8, texts[index], "-")) return arguments.refuse(text, " needs a value");
                    try arguments.take(option, texts[index]);
                },
            }
        }
        const kinds = [_]bool{ arguments.vpcs.len > 0, arguments.ids.len > 0, arguments.tags.len > 0 };
        const count = std.mem.countScalar(bool, &kinds, true);
        if (count == 0 and arguments.regions.len == 0) return arguments.refuse("adopt needs a filter. Give --region, --vpc, --id or --tag", "");
        if (count > 1) return arguments.refuse("Give only one of --vpc, --id and --tag", "");
    }

    fn take(arguments: *Arguments, option: Option, value: []const u8) error{Usage}!void {
        switch (option) {
            .@"--region" => {
                if (!castor.adoption_reader.is_region(value)) return arguments.refuse("--region needs a region that castor knows, such as us-east-1, and not ", value);
                try arguments.add(&arguments.regions, value);
            },
            .@"--vpc" => {
                if (!castor.adoption_reader.is_vpc_id(value)) return arguments.refuse("--vpc needs an ID such as vpc-0123456789abcdef0, and not ", value);
                try arguments.add(&arguments.vpcs, value);
            },
            .@"--id" => {
                if (!castor.adoption_reader.is_adoptable_id(value)) return arguments.refuse("--id needs the ID of a resource that castor can adopt, such as subnet-0123456789abcdef0, and not ", value);
                try arguments.add(&arguments.ids, value);
            },
            .@"--tag" => {
                const key, const tag_value = std.mem.cutScalar(u8, value, '=') orelse return arguments.refuse("--tag needs a key and a value, such as team=web, and not ", value);
                if (arguments.tags.len == arguments.tags.items.len) return arguments.refuse("Too many options --tag", "");
                arguments.tags.items[arguments.tags.len] = .{ .key = key, .value = tag_value };
                arguments.tags.len += 1;
            },
            .@"--account" => {
                if (!castor.adoption_reader.is_account_id(value)) return arguments.refuse("--account needs an ID of 12 digits, and not ", value);
                arguments.account_id = value;
            },
            .@"--account-name" => {
                if (!castor.adoption_reader.is_account_name(value)) return arguments.refuse("--account-name needs 1 to 256 characters, and not ", value);
                arguments.account_name = value;
            },
            // It has no value.
            .@"--json" => unreachable,
        }
    }

    /// Adds a value that the list does not have yet.
    fn add(arguments: *Arguments, list: *List([]const u8), value: []const u8) error{Usage}!void {
        for (list.slice()) |known| {
            if (std.mem.eql(u8, known, value)) return;
        }
        if (list.len == list.items.len) return arguments.refuse("Too many values for one option. The last one is ", value);
        list.items[list.len] = value;
        list.len += 1;
    }

    fn refuse(arguments: *Arguments, first: []const u8, second: []const u8) error{Usage} {
        arguments.mistake = .{ first, second };
        return error.Usage;
    }

    fn search(arguments: *const Arguments) castor.AdoptionReport.Search {
        if (arguments.ids.len > 0) return .ids;
        return if (arguments.vpcs.len > 0) .vpcs else .everything;
    }

    fn options(arguments: *const Arguments, first_region: ?[]const u8) castor.adopt.Options {
        const regions = arguments.regions.slice();
        var find: castor.adoption_reader.Options = .{
            .regions = regions,
            .vpc_ids = arguments.vpcs.slice(),
            .ids = arguments.ids.slice(),
            .tags = .{ .entries = arguments.tags.slice() },
        };
        if (first_region) |name| find.first_region = name;
        return .{ .find = find, .account_id = arguments.account_id, .account_name = arguments.account_name };
    }
};

/// Finds the resources, and prints their code and the report. Returns whether there is any code.
pub fn run(init: std.process.Init, arguments: *const Arguments, reporter: Reporter) !bool {
    const region = init.environ_map.get("AWS_REGION");
    if (region) |name| if (arguments.regions.len == 0 and !castor.adoption_reader.is_region(name)) return refuse(reporter, "AWS_REGION is {f}, which castor does not know. Set it to a region such as us-east-1", .{visible(name)});
    const random: std.Random.IoSource = .{ .io = init.io };
    const crypto = stdx.crypto.init(.detect(), random.interface());
    const options = aws_client.AwsClient.Options.from_environment(init.environ_map, crypto) catch |err| return refuse(reporter, "{s}", .{aws_client.reason(err)});
    var client: aws_client.AwsClient = undefined;
    try client.init(init.gpa, init.io, options);
    defer client.deinit(init.gpa);
    var adopter: castor.adopt.Adopter = undefined;
    try adopter.init(init.gpa);
    defer adopter.deinit(init.gpa);
    adopter.run(&client, arguments.options(region)) catch |err| return refuse_run(reporter, &adopter, &client, err);
    try show(reporter, .{ .adopter = &adopter, .search = arguments.search() });
    return adopter.source.len > 0;
}

/// Prints the code to the standard output and the report to the standard error, so that a person can send only the code to a
/// file. With JSON, the standard output gets both.
fn show(reporter: Reporter, report: castor.AdoptionReport) !void {
    const output = reporter.output.writer;
    if (reporter.json != null) return report.write_json(output);
    try output.writeAll(report.adopter.source);
    // In a terminal, the report comes after the code.
    try output.flush();
    var buffer: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(reporter.io, &buffer);
    if (report.adopter.source.len > 0) try stderr.interface.writeByte('\n');
    try report.write(&stderr.interface);
    try stderr.interface.flush();
}

fn visible(text: []const u8) castor.VisibleText {
    return .{ .text = text };
}

fn refuse_run(reporter: Reporter, adopter: *const castor.adopt.Adopter, client: *const aws_client.AwsClient, err: anyerror) !bool {
    switch (err) {
        error.UnknownId => return refuse(reporter, "no region that castor searched has {f}{f}", .{ visible(adopter.unknown_id), RefusedRegions{ .regions = adopter.draft.regions.items } }),
        error.UnknownAccount => return refuse(reporter, "AWS does not say which account owns these resources. Give the ID of your account with --account", .{}),
        error.SeveralAccounts => return refuse(reporter, "the resources belong to several accounts, such as {f} and {f}. Give the ID of yours with --account", .{ visible(adopter.owners[0]), visible(adopter.owners[1]) }),
        error.MissingPermission => return refuse(reporter, "AWS does not allow {s}. castor needs it to look up what the found resources refer to", .{adopter.missing_permission}),
        error.SourceTooLong, error.TooManyResults, error.TooManyPages => return refuse(reporter, "there are more resources than one run can take. Search a part of them with --region, --vpc or --tag", .{}),
        error.RefusedFile => return refuse(reporter, "castor made code that its own checks refuse. This is a mistake in castor, so please report it: {f}", .{visible(adopter.configuration.evaluator.failure.message())}),
        error.ChangedAtProvider => {
            const mismatch = adopter.mismatch.?;
            const resource = mismatch.resource;
            const field = mismatch.field orelse return refuse(reporter, "{s} {f} is not in the account any more. Run castor adopt again", .{ resource.function, visible(resource.id) });
            return refuse(reporter, "{s} of {s} {f} changed while castor ran. Run castor adopt again. If the error stays, please report it", .{ field, resource.function, visible(resource.id) });
        },
        error.ServiceError => return reporter.refuse_answer(client.service_error),
        else => return refuse(reporter, "{s}", .{aws_client.reason(err)}),
    }
}

/// Writes the regions that castor could not search, because an unknown ID can be there.
const RefusedRegions = struct {
    regions: []const castor.adopt.Region,

    pub fn format(refused: RefusedRegions, writer: *Io.Writer) Io.Writer.Error!void {
        var separator: []const u8 = ". castor did not search ";
        for (refused.regions) |region| {
            const reason = region.refusal orelse continue;
            try writer.print("{s}{f} ({f})", .{ separator, visible(region.name), visible(reason) });
            separator = ", ";
        }
    }
};

/// Prints why castor cannot adopt anything.
fn refuse(reporter: Reporter, comptime format: []const u8, arguments: anytype) !bool {
    var reason: Io.Writer.Allocating = .init(reporter.gpa);
    defer reason.deinit();
    try reason.writer.print(format, arguments);
    return reporter.refuse_command(reason.written());
}

fn expect_mistake(expected: []const u8, texts: []const []const u8) !void {
    var arguments: Arguments = .{};
    try std.testing.expectError(error.Usage, arguments.parse(texts));
    var buffer: [256]u8 = undefined;
    try std.testing.expectEqualStrings(expected, try std.fmt.bufPrint(&buffer, "{s}{s}", .{ arguments.mistake[0], arguments.mistake[1] }));
}

test "mistakes in the arguments" {
    try expect_mistake("Unknown option: --all", &.{"--all"});
    try expect_mistake("Unexpected argument: web.star", &.{ "--region", "us-east-1", "web.star" });
    for ([_][]const []const u8{ &.{}, &.{"--json"}, &.{ "--account", "123456789012" } }) |texts| try expect_mistake("adopt needs a filter. Give --region, --vpc, --id or --tag", texts);
    try expect_mistake("--region needs a value", &.{"--region"});
    try expect_mistake("--region needs a value", &.{ "--region", "--json" });
    try expect_mistake("--region needs a region that castor knows, such as us-east-1, and not us-east-9", &.{ "--region", "us-east-9" });
    try expect_mistake("--vpc needs an ID such as vpc-0123456789abcdef0, and not web", &.{ "--vpc", "web" });
    try expect_mistake("--id needs the ID of a resource that castor can adopt, such as subnet-0123456789abcdef0, and not i-0123456789abcdef0", &.{ "--id", "i-0123456789abcdef0" });
    try expect_mistake("--tag needs a key and a value, such as team=web, and not team", &.{ "--tag", "team" });
    try expect_mistake("--account needs an ID of 12 digits, and not web", &.{ "--account", "web" });
    try expect_mistake("--account-name needs 1 to 256 characters, and not ", &.{ "--id", "vpc-01234567", "--account-name", "" });
    try expect_mistake("Give only one of --vpc, --id and --tag", &.{ "--tag", "team=web", "--id", "vpc-01234567" });
}

test "the options in any order" {
    var arguments: Arguments = .{};
    try arguments.parse(&.{ "--id", "vpc-01234567", "--id", "vpc-01234567", "--region", "eu-west-1", "--json" });
    try std.testing.expect(arguments.is_json);
    try std.testing.expectEqual(1, arguments.options(null).find.ids.len);
    try std.testing.expectEqualStrings("us-east-1", arguments.options(null).find.first_region);
    try std.testing.expectEqualStrings("eu-west-1", arguments.options("eu-west-1").find.first_region);
}
