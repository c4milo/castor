//! Checks what `castor apply` prints, as text and as JSON Lines.
const std = @import("std");
const apply_support = @import("apply_support.zig");
const castor = @import("castor");
const support = @import("comparison_support.zig");

const Run = apply_support.Run;
const Writer = std.Io.Writer;
const testing = std.testing;

fn view_on(run: *const Run, writer: *Writer) castor.ProgressView {
    return .{ .resources = &run.self.configuration.resources, .apply = &run.apply, .layout = .init(&run.self.configuration.resources, &run.apply), .canvas = .{ .terminal = .{ .writer = writer, .mode = .no_color } }, .started_ms = 1_000 };
}

fn expect_contains(text: []const u8, part: []const u8) !void {
    if (std.mem.find(u8, text, part) != null) return;
    std.debug.print("not there: {s}\nin: {s}\n", .{ part, text });
    return error.TestUnexpectedResult;
}

/// Writes the lines of all the resources, and the totals.
fn write_all(run: *const Run, writer: *Writer) !void {
    const view = view_on(run, writer);
    for (0..run.apply.items.len) |index| try view.write_ended(index, false);
    try view.write_total(0, null);
}

test "the result has the reason of each resource that castor did not create" {
    const run = try Run.start(apply_support.network_source);
    defer run.end();
    run.client.refused_action = "AllocateAddress";
    try run.finish();
    var buffer: [4096]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write_all(run, &writer);
    try expect_contains(writer.buffered(), "✓ aws.vpc web                          created    vpc-");
    try expect_contains(writer.buffered(),
        \\✗ aws.eip nat                          failed     a.star:8
        \\    the account has too many (VpcLimitExceeded)
        \\- aws.nat_gateway nat                  skipped
        \\    It needs aws.eip nat, which failed
        \\5 created, 1 failed, 1 skipped
        \\
    );
}

test "the result says when castor does not know whether AWS made a resource" {
    const run = try Run.start(support.vpc_source);
    defer run.end();
    run.client.dropped_action = "CreateVpc";
    run.client.dropped_count = 1;
    try run.finish();
    var buffer: [1024]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write_all(run, &writer);
    try testing.expectEqualStrings(
        \\✗ aws.vpc web  failed     a.star:3
        \\    no answer
        \\    castor does not know whether AWS made it. Wait some minutes, and then run castor apply again, which looks for it
        \\0 created, 1 failed
        \\
    , writer.buffered());
}

test "the live part shows each running resource, and no more lines than the terminal has" {
    const run = try Run.start(apply_support.network_source);
    defer run.end();
    var buffer: [4096]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    _ = run.apply.poll(run.now_ms);
    try view_on(run, &writer).write_live(63_000, 24);
    try expect_contains(writer.buffered(), "⠋ aws.vpc web                          creating    1m 2s\n");
    try expect_contains(writer.buffered(), " ────────────────────────  0 of 7   1m 2s\n 3 running, 4 waiting\n");
    writer.end = 0;
    try view_on(run, &writer).write_wait(63_000);
    try testing.expectEqualStrings("castor still works after 1m 2s: 3 running (aws.vpc web, aws.internet_gateway web, aws.eip nat), 4 waiting\n", writer.buffered());
    writer.end = 0;
    run.apply.stop();
    try view_on(run, &writer).write_live(63_000, 4);
    try testing.expectEqual(3, std.mem.countScalar(u8, writer.buffered(), '\n'));
    try expect_contains(writer.buffered(), " 3 running, 4 not started\n Stopping: castor creates nothing more.");
    try run.finish();
}

test "the live part with colors ends with a line end, and fits in its rows" {
    const run = try Run.start(apply_support.network_source);
    defer run.end();
    _ = run.apply.poll(run.now_ms);
    for ([_]bool{ false, true }) |is_stopping| {
        if (is_stopping) run.apply.stop();
        for (0..10) |rows| {
            var buffer: [8192]u8 = undefined;
            var writer: Writer = .fixed(&buffer);
            var view = view_on(run, &writer);
            view.canvas.terminal.mode = .escape_codes;
            try view.write_live(63_000, rows);
            try testing.expect(std.mem.countScalar(u8, writer.buffered(), '\n') <= rows);
            if (writer.end > 0) try testing.expectEqual('\n', writer.buffered()[writer.end - 1]);
        }
    }
    try run.finish();
}

test "the first lines name each region with something to create" {
    const run = try Run.start(support.vpc_source ++ "aws.vpc(name = \"eu\", region = aws.region(account = production, name = \"eu-west-1\"), cidr_block = \"10.1.0.0/16\")\n");
    defer run.end();
    try run.finish();
    var buffer: [1024]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    const view = view_on(run, &writer);
    try view.write_start();
    try testing.expectEqualStrings(
        \\AWS › production 111122223333 › us-east-1   1 to create
        \\AWS › production 111122223333 › eu-west-1   1 to create
        \\
        \\
    , writer.buffered());
    writer.end = 0;
    // With several regions, each line has its region. The account is the same for all of them.
    try view.write_ended(1, true);
    try testing.expectStringStartsWith(writer.buffered(), "✓ aws.vpc eu   eu-west-1  created        0s  vpc-");
}

test "a later run first lists what AWS has, with its IDs" {
    const run = try Run.start(support.vpc_source ++ "gateway = aws.internet_gateway(name = \"web\", region = region)\n");
    defer run.end();
    run.client.refused_action = "CreateInternetGateway";
    try run.finish();
    run.client.refused_action = "";
    try run.restart();
    var buffer: [1024]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try view_on(run, &writer).write_start();
    // An empty line separates the live part from the list.
    try view_on(run, &writer).write_live(1_000, 24);
    try expect_contains(writer.buffered(), "us-east-1   1 to create\n\n= aws.vpc web               unchanged      0s  vpc-");
    try expect_contains(writer.buffered(), "\n\n ────────────────────────  0 of 1   0s\n 0 running, 1 waiting\n");
    try run.finish();
    try run.restart();
    try run.finish();
    try run.expect(&.{ .same, .same });
    writer.end = 0;
    const view = view_on(run, &writer);
    try view.write_start();
    try view.write_total(0, null);
    const states = run.self.comparison.states.items;
    var expected_buffer: [1024]u8 = undefined;
    try testing.expectEqualStrings(try std.fmt.bufPrint(&expected_buffer,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\= aws.vpc web               unchanged      0s  {s}
        \\= aws.internet_gateway web  unchanged      0s  {s}
        \\0 created, 2 unchanged
        \\
    , .{ states[0].found.id.?, states[1].found.id.? }), writer.buffered());
}

test "the list has the region of each resource, also of a region with nothing to create" {
    const eu = "eu = aws.vpc(name = \"eu\", region = aws.region(account = production, name = \"eu-west-1\"), cidr_block = \"10.1.0.0/16\")\n";
    const attachment = "gateway = aws.internet_gateway(name = \"web\", region = region)\naws.vpc_gateway_attachment(vpc = web, internet_gateway = gateway)\n";
    const run = try Run.start(support.vpc_source ++ attachment ++ eu ++ "aws.eip(name = \"nat\", region = region)\n");
    defer run.end();
    run.client.refused_action = "AllocateAddress";
    try run.finish();
    try run.restart();
    var buffer: [1024]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try view_on(run, &writer).write_start();
    try testing.expectStringStartsWith(writer.buffered(), "AWS › production 111122223333 › us-east-1   1 to create\nAWS › production 111122223333 › eu-west-1\n\n= aws.vpc web ");
    try expect_contains(writer.buffered(), "= aws.vpc_gateway_attachment web, web  us-east-1  unchanged      0s\n= aws.vpc eu                           eu-west-1  unchanged      0s  vpc-");
    try run.finish();
}

test "the result says what the next run does with a resource that castor did not finish" {
    const run = try Run.start(apply_support.network_source);
    defer run.end();
    run.client.gateway_state = "pending";
    // AWS must have the NAT gateway before the stop.
    while (run.apply.counts().get(.created) < 6 or !run.apply.work_of(apply_support.nat).is_created) run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms).?);
    run.apply.stop();
    try run.finish();
    var buffer: [4096]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write_all(run, &writer);
    try expect_contains(writer.buffered(),
        \\
        \\    AWS still makes it. The next castor apply waits for it
        \\6 created, 1 stopped
        \\Run castor apply again to create the rest
        \\
    );
}

test "the result only counts the resources that castor never created" {
    const run = try Run.start(apply_support.network_source);
    defer run.end();
    run.apply.stop();
    try run.finish();
    var buffer: [1024]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write_all(run, &writer);
    try testing.expectEqualStrings("0 created, 7 not created\nRun castor apply again to create the rest\n", writer.buffered());
}

test "a resource without its attributes needs the help of a person" {
    const run = try Run.start(apply_support.network_source);
    defer run.end();
    run.client.refused_action = "ModifySubnetAttribute";
    try run.finish();
    var buffer: [4096]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write_all(run, &writer);
    try expect_contains(writer.buffered(), "    AWS has it, but without all its arguments. castor cannot change it yet, so the next castor apply refuses the file.");
}

test "castor repeats a failure that other lines moved away" {
    var source: std.Io.Writer.Allocating = .init(testing.allocator);
    defer source.deinit();
    try source.writer.writeAll(support.vpc_source);
    for (0..12) |index| try source.writer.print("aws.internet_gateway(name = \"g{d}\", region = region)\n", .{index});
    const run = try Run.start(source.written());
    defer run.end();
    run.client.refused_action = "CreateVpc";
    try run.finish();
    var buffer: [1024]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try view_on(run, &writer).repeat_failures();
    try testing.expectStringStartsWith(writer.buffered(), "\n✗ aws.vpc web");
    try testing.expectEqual(3, std.mem.countScalar(u8, writer.buffered(), '\n'));
}

test "the JSON has a line for each resource that was not there, and the summary" {
    const run = try Run.start(apply_support.network_source);
    defer run.end();
    run.client.refused_action = "AllocateAddress";
    try run.finish();
    var buffer: [8192]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    const lines: castor.ResultLines = .{ .json = .{ .writer = &writer, .folder_path = "." }, .configuration = &run.self.configuration, .apply = &run.apply };
    try lines.write_all(2);
    try testing.expectEqual(8, std.mem.countScalar(u8, writer.buffered(), '\n'));
    try expect_contains(writer.buffered(),
        \\"provider":"aws","account":"111122223333","region":"us-east-1","status":"failed","id":null,"message":"the account has too many","code":"VpcLimitExceeded"}
    );
    try expect_contains(writer.buffered(),
        \\"status":"skipped","id":null,"needs":{"ref":"aws.eip","name":"nat","account":"111122223333","region":"us-east-1"}}
        \\{"type":"summary","created":5,"ready":0,"failed":1,"skipped":1,"stopped":0,"not_created":0,"same":0,"undeclared":2}
        \\
    );
    writer.end = 0;
    // castor never started it, so it has no time.
    try lines.write_result(apply_support.nat, "progress", true);
    try testing.expectEqual(null, std.mem.find(u8, writer.buffered(), "milliseconds"));
}

test "a refusal names the resource and what castor cannot do" {
    const run = try Run.start(support.vpc_source);
    defer run.end();
    try run.finish();
    var buffer: [512]u8 = undefined;
    for ([_]struct { @FieldType(castor.apply.Refusal, "reason"), []const u8 }{
        .{ .change, "aws.vpc web (a.star:3) needs a change, and castor cannot do that yet. castor changed nothing." },
        .{ .replace, "aws.vpc web (a.star:3) needs a replacement, and castor cannot do that yet. castor changed nothing." },
        .{ .{ .create = "" }, "aws.vpc web (a.star:3) is of a type that castor cannot create yet. castor changed nothing." },
        .{ .{ .create = "with vpn_gateway" }, "aws.vpc web (a.star:3) is new, and castor cannot create it with vpn_gateway yet. castor changed nothing." },
    }) |case| {
        var writer: Writer = .fixed(&buffer);
        try castor.apply.write_refusal(&run.self.configuration.resources, .{ .index = 0, .reason = case[0] }, &writer);
        try testing.expectStringStartsWith(writer.buffered(), case[1]);
    }
}
