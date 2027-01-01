//! What castor hides in a problem with a data source that the text of `mask` needs.
const std = @import("std");
const castor = @import("castor");
const reader_test = @import("data_source_reader_test.zig");

const Lookup = reader_test.Lookup;
const preamble = reader_test.preamble;
const hidden_message = "\"message\":\"a mistake in the text of mask, and castor does not print its message\"";
const hidden_parts = "\"headline\":\"The text in mask() has a mistake\",\"help\":\"The message can have a part of the text, so castor does not print it. Put quotes around the text, and check the names of variables, functions and arguments. mask() takes one argument, text\"";

test "several matches in a function that mask calls" {
    var lookup: Lookup = try .start(preamble ++
        \\def find() -> str:
        \\    return str(aws.data.vpc(region = region, tags = {"team": "network"}))
        \\x = mask(find())
    );
    defer lookup.end();
    for (0..2) |_| _ = try reader_test.make_vpc(lookup.shared.client.virginia, "10.0.0.0/16", &reader_test.network_tag);
    try lookup.expect_lines("{\"type\":\"error\",\"kind\":\"lookup\"," ++ hidden_message ++ ",\"file\":\"a.star\",\"line\":5,\"column\":25," ++ hidden_parts ++
        \\,"reason":"several_matches","matches":[],"calls":[{"function":"find","file":"a.star","line":5,"column":28},{"function":"<toplevel>","file":"a.star","line":6,"column":14}]}
        \\
    );
}

test "a wrong value in the parentheses of mask" {
    var lookup: Lookup = try .start(preamble ++
        \\x = mask(str(aws.data.vpc(region = region, tags = {"team": "network"}, cidr_block = "10.9.0.0/16")))
    );
    defer lookup.end();
    _ = try reader_test.make_vpc(lookup.shared.client.virginia, "10.0.0.0/16", &reader_test.network_tag);
    try lookup.expect_lines("{\"type\":\"error\",\"kind\":\"lookup\"," ++ hidden_message ++ ",\"file\":\"a.star\",\"line\":4,\"column\":23," ++ hidden_parts ++
        \\,"reason":"other_value","calls":[{"function":"<toplevel>","file":"a.star","line":4,"column":26}]}
        \\
    );
}

test "a missing permission keeps its message, and the line hides the text" {
    var lookup: Lookup = try .start(preamble ++
        \\x = mask(str(aws.data.vpc(region = region, tags = {"team": "network"})))
    );
    defer lookup.end();
    var client: reader_test.RefusingClient = .{ .session = lookup.shared.client.virginia, .allowed = 0 };
    try lookup.reader.read(&lookup.shared.configuration.resources, &client);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const report: castor.LookupReport = .{ .configuration = &lookup.shared.configuration, .reader = &lookup.reader, .sources = &.{lookup.source} };
    const problems = try report.find_problems(arena.allocator());
    try std.testing.expectEqualStrings("aws.data.vpc: AWS does not let castor read the VPC", problems[0].found.text);
    const lines = problems[0].found.shown.excerpt.?.lines;
    try std.testing.expectEqualStrings("x = mask(str(aws.data.vpc(region = region, tags = {\"****\": \"*******\"})))", lines[lines.len - 1]);
}
