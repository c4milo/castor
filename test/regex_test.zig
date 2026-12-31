//! What castor gives files of the module `regex`, and the place of its mistakes. alondra tests the functions themselves.
const std = @import("std");
const castor = @import("castor");
const expect_success = @import("mistake_support.zig").expect_success;

test "a search gives the groups by name, and an annotation can name its result" {
    try expect_success(
        \\def team_of(match: Match | None) -> str | None:
        \\    return None if match == None else match.named["team"]
        \\
        \\pattern = r"^(?P<team>[a-z]+)-(?P<environment>prod|test)$"
        \\teams = [team_of(regex.search(pattern, name)) for name in ["web-prod", "web"]]
        \\[fail("got %s" % teams) for _ in range(1) if teams != ["web", None]]
    );
}

test "a file can replace and split" {
    try expect_success(
        \\replaced = regex.sub(r"(\w+)=(?P<value>\w+)", r"\g<value>=\1", "a=1 b=2")
        \\parts = regex.split(r"\s*[,;]\s*", "a , b;c")
        \\[fail("got %s and %s" % (replaced, parts)) for _ in range(1) if replaced != "1=a 2=b" or parts != ["a", "b", "c"]]
    );
}

/// Runs the source, and expects a failure at the call on its second line.
fn expect_failure_at_call(steps_max: u64, source: []const u8, message: []const u8) !void {
    var configuration: castor.Configuration = undefined;
    try configuration.init(std.testing.allocator, .{ .steps_max = steps_max });
    defer configuration.deinit(std.testing.allocator);
    try std.testing.expectError(error.Failed, configuration.run("a.star", source));
    const failure = &configuration.evaluator.failure;
    try std.testing.expectEqualStrings(message, failure.message());
    try std.testing.expectEqual(2, failure.position.line);
    try std.testing.expectEqual("regex.search(".len, failure.position.column);
}

test "a mistake in a pattern has the place of the call" {
    try expect_failure_at_call(castor.limits.steps_max, "name = 'web'\nregex.search('(', name)", "search: at byte 0: a \"(\" has no \")\" in the pattern \"(\"");
    // In RE2, `\10` is a character. The search would find nothing, without an error.
    try expect_failure_at_call(castor.limits.steps_max, "name = 'aa'\nregex.search(r'(a)\\10', name)", "search: at byte 3: a backreference, such as \"\\10\", is not supported (write a character in a form such as \"\\x08\") in the pattern \"(a)\\\\10\"");
}

test "a search that reaches the limit of steps stops at its call" {
    // Each byte can start a match, so the search does about 1,000 steps of work for each one. A lower limit makes the test fast.
    try expect_failure_at_call(100_000, "text = 'a' * 1000000\nregex.search('a{1000}b', text)", "the limit of 100000 steps was reached");
}
