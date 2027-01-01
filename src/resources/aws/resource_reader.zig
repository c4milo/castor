//! Asks EC2 for resources: all of one type, those of a VPC, or those that an ID or tags select.
//!
//! `source` sends the requests and keeps the memory. It is a value with these methods:
//!
//! - `fn call(source, region, operation: anytype, answer: []u8) !@TypeOf(operation).Output`
//! - `fn page_memory(source) []u8`: the memory for one page.
//! - `fn keep(source, text: []const u8) ![]const u8`: a copy of a text that stays valid until the end of the calls.
//!
//! `region` is any value that `call` takes.
const std = @import("std");
const ec2 = @import("aws").ec2;
const limits = @import("../../limits.zig");
const scope = @import("../scope.zig");

const Filter = ec2.Filter;
const Tags = scope.Tags;

/// What a caller looks for.
pub const Selector = union(enum) {
    id: []const u8,
    /// A resource must have each of these tags. castor compares their exact text.
    tags: Tags,
    /// The ID of a VPC, for the resources in it.
    vpc: []const u8,
    all,
};

/// Gives each selected resource to `context.take(match)`. `match` has these fields:
///
/// - `selector`: the position of its selector in `selectors`. A selector that matches nothing is never given, and one that
///   matches several resources is given for each. The caller decides whether that is an error.
/// - `actual`: the resource, an element of the output. It is valid only during the call.
/// - `position`: its position in the list of the page. The raw answer of the client is still that page during the call.
///
/// A resource that several selectors match is given for each of them. `Kind` is one of the types that `compare_tagged` of
/// comparison.zig takes. These declarations of it are only for this function:
///
/// - `id_filter`: the filter that takes IDs, if the request has one. Without it, this reads all the resources of the type.
/// - `vpc_filter`: the filter that takes the ID of a VPC, if the request has one.
/// - `fn is_in_vpc(actual, vpc_id) bool`, for a type without `vpc_filter`. A type with neither has nothing in a VPC.
///
/// An unknown ID in a filter is no error. In a list such as `VpcIds`, it makes the whole request fail.
pub fn read(source: anytype, comptime Kind: type, region: anytype, selectors: []const Selector, context: anytype) !void {
    try read_ids(source, Kind, region, selectors, context);
    for (selectors, 0..) |selector, index| {
        const page: Page(Kind, @TypeOf(context)) = .{ .selectors = selectors[index..][0..1], .first = index, .context = context };
        switch (selector) {
            .id => {},
            .tags => |tags| try read_tagged(source, Kind, region, tags, page),
            .vpc => |vpc_id| if (@hasDecl(Kind, "vpc_filter")) {
                try each_page(source, region, filtered(Kind, &.{.{ .name = Kind.vpc_filter, .values = &.{vpc_id} }}), page);
            } else if (@hasDecl(Kind, "is_in_vpc")) try each_page(source, region, request_of(Kind), page),
            .all => try each_page(source, region, request_of(Kind), page),
        }
    }
}

/// Asks for each page of a list, and gives it to `context.take(output)`. Some lists of AWS have no pages.
pub fn each_page(source: anytype, region: anytype, operation: anytype, context: anytype) !void {
    if (!@hasField(@TypeOf(operation), "max_results")) return context.take(try source.call(region, operation, source.page_memory()));
    var request = operation;
    request.max_results = limits.page_resources_max;
    for (0..limits.answer_pages_max) |_| {
        const output = try source.call(region, request, source.page_memory());
        try context.take(output);
        const token = output.next_token orelse return;
        // Some operations end the last page with an empty token.
        if (token.len == 0) return;
        // The next page replaces this one in memory.
        request.next_token = try source.keep(token);
    }
    return error.TooManyPages;
}

/// The request for the resources that all these filters let through.
pub fn filtered(comptime Kind: type, filters: []const Filter) Kind.Describe {
    var request = request_of(Kind);
    @field(request, filter_parameter(Kind)) = filters;
    return request;
}

/// The request without a filter.
pub fn request_of(comptime Kind: type) Kind.Describe {
    return if (@hasDecl(Kind, "request")) Kind.request else .{};
}

/// AWS names this parameter in the singular for NAT gateways.
fn filter_parameter(comptime Kind: type) []const u8 {
    return if (@hasField(Kind.Describe, "filters")) "filters" else "filter";
}

/// Asks for many IDs at once.
fn read_ids(source: anytype, comptime Kind: type, region: anytype, selectors: []const Selector, context: anytype) !void {
    var ids: [limits.filter_values_max][]const u8 = undefined;
    var ids_len: usize = 0;
    var first: usize = 0;
    for (selectors, 0..) |selector, index| {
        if (selector != .id) continue;
        ids[ids_len] = selector.id;
        ids_len += 1;
        if (ids_len < ids.len) continue;
        try read_id_group(source, Kind, region, ids[0..ids_len], Page(Kind, @TypeOf(context)){ .selectors = selectors[first .. index + 1], .first = first, .context = context });
        ids_len = 0;
        first = index + 1;
    }
    if (ids_len == 0) return;
    try read_id_group(source, Kind, region, ids[0..ids_len], Page(Kind, @TypeOf(context)){ .selectors = selectors[first..], .first = first, .context = context });
}

fn read_id_group(source: anytype, comptime Kind: type, region: anytype, ids: []const []const u8, page: anytype) !void {
    var ids_page = page;
    ids_page.has_only_ids = true;
    if (!@hasDecl(Kind, "id_filter")) return each_page(source, region, request_of(Kind), ids_page);
    try each_page(source, region, filtered(Kind, &.{.{ .name = Kind.id_filter, .values = ids }}), ids_page);
}

fn read_tagged(source: anytype, comptime Kind: type, region: anytype, tags: Tags, page: anytype) !void {
    var filters: [limits.filters_max]Filter = undefined;
    // More filters only make the answer smaller, because `is_selected` compares each tag.
    const len = @min(tags.entries.len, filters.len);
    var values: [limits.filters_max][1][]const u8 = undefined;
    for (tags.entries[0..len], filters[0..len], values[0..len]) |tag, *filter, *value| {
        var name: [limits.tag_filter_bytes_max]u8 = undefined;
        value[0] = try source.keep(try write_pattern(&name, tag.value));
        filter.* = .{ .name = try source.keep(std.fmt.bufPrint(&name, "tag:{s}", .{tag.key}) catch return error.TooManyResults), .values = value };
    }
    try each_page(source, region, filtered(Kind, filters[0..len]), page);
}

/// Writes a value for a filter, in which `\` changes the meaning of the next character, `?` is any character, and `*` any
/// text. The pattern lets the value through, and perhaps others too.
fn write_pattern(buffer: []u8, value: []const u8) error{TooManyResults}![]const u8 {
    if (value.len > buffer.len) return error.TooManyResults;
    _ = std.mem.replace(u8, value, "\\", "?", buffer);
    return buffer[0..value.len];
}

/// Finds the selected resources of a page.
fn Page(comptime Kind: type, comptime Context: type) type {
    return struct {
        selectors: []const Selector,
        /// The position of the first of `selectors` in the list of the caller.
        first: usize,
        context: Context,
        has_only_ids: bool = false,

        pub fn take(page: @This(), output: Kind.Describe.Output) !void {
            if (!@hasDecl(Kind, "groups")) return page.take_list(@field(output, Kind.list), 0);
            var position: usize = 0;
            for (@field(output, Kind.groups)) |group| {
                const list = @field(group, Kind.list);
                try page.take_list(list, position);
                position += list.len;
            }
        }

        fn take_list(page: @This(), list: anytype, start: usize) !void {
            for (list, start..) |actual, position| try give_matches(Kind, page, actual, position);
        }
    };
}

fn give_matches(comptime Kind: type, page: anytype, actual: anytype, position: usize) !void {
    for (page.selectors, page.first..) |selector, index| {
        if (page.has_only_ids and selector != .id) continue;
        if (is_selected(Kind, selector, actual)) try page.context.take(.{ .selector = index, .actual = actual, .position = position });
    }
}

fn is_selected(comptime Kind: type, selector: Selector, actual: anytype) bool {
    return switch (selector) {
        .id => |id| std.mem.eql(u8, id, @field(actual, Kind.id)),
        .tags => |tags| for (tags.entries) |tag| {
            const value = find_tag(tags_of(Kind, actual), tag.key) orelse break false;
            if (!std.mem.eql(u8, value, tag.value)) break false;
        } else true,
        .vpc => |vpc_id| if (@hasDecl(Kind, "is_in_vpc")) Kind.is_in_vpc(actual, vpc_id) else true,
        .all => true,
    };
}

/// The tags of a resource in an answer.
pub fn tags_of(comptime Kind: type, actual: anytype) @FieldType(@TypeOf(actual), if (@hasDecl(Kind, "tags")) Kind.tags else "tags") {
    return @field(actual, if (@hasDecl(Kind, "tags")) Kind.tags else "tags");
}

/// The value of a tag, or null when no tag has the key.
pub fn find_tag(tags: anytype, key: []const u8) ?[]const u8 {
    for (tags) |tag| {
        if (std.mem.eql(u8, tag.key orelse continue, key)) return tag.value orelse "";
    }
    return null;
}

/// A type of resources in memory, for the tests.
const Shelf = struct {
    pub const list = "books";
    pub const id = "book_id";
    pub const id_filter = "book-id";
    pub const vpc_filter = "vpc-id";

    const Tag = struct { key: ?[]const u8, value: ?[]const u8 };
    const Book = struct { book_id: []const u8, tags: []const Tag };

    pub const Describe = struct {
        filters: []const Filter = &.{},
        max_results: ?i32 = null,
        next_token: ?[]const u8 = null,

        pub const Output = struct { books: []const Book, next_token: ?[]const u8 };
    };
};

/// Has the books 0, 1 and so on, two on a page. It ignores the filters, as a service that lets too much through.
const Library = struct {
    log: *std.Io.Writer,
    texts: *std.ArrayList(u8),

    const books = [_]Shelf.Book{
        .{ .book_id = "b-0", .tags = &.{.{ .key = "team", .value = "a*" }} },
        .{ .book_id = "b-1", .tags = &.{ .{ .key = "team", .value = "ab" }, .{ .key = "stage", .value = "live" } } },
        .{ .book_id = "b-2", .tags = &.{.{ .key = "team", .value = "a*" }} },
    };

    pub fn call(library: Library, _: u8, request: Shelf.Describe, _: []u8) !Shelf.Describe.Output {
        for (request.filters) |filter| {
            try library.log.print("{s}:{d} ", .{ filter.name, filter.values.len });
            if (filter.values.len == 1) try library.log.print("{s} ", .{filter.values[0]});
        }
        const is_last = request.next_token != null;
        return .{ .books = if (is_last) books[2..] else books[0..2], .next_token = if (is_last) "" else "2" };
    }

    pub fn page_memory(_: Library) []u8 {
        return &.{};
    }

    pub fn keep(library: Library, text: []const u8) ![]const u8 {
        const start = library.texts.items.len;
        try library.texts.appendSliceBounded(text);
        return library.texts.items[start..];
    }

    pub fn take(library: Library, match: anytype) !void {
        try library.log.print("{d}={s}@{d} ", .{ match.selector, match.actual.book_id, match.position });
    }
};

fn expect_read(expected: []const u8, selectors: []const Selector) !void {
    var log_buffer: [1024]u8 = undefined;
    var log: std.Io.Writer = .fixed(&log_buffer);
    var texts_buffer: [256]u8 = undefined;
    var texts: std.ArrayList(u8) = .initBuffer(&texts_buffer);
    const library: Library = .{ .log = &log, .texts = &texts };
    try read(library, Shelf, @as(u8, 0), selectors, library);
    try std.testing.expectEqualStrings(expected, log.buffered());
}

test "an ID, an ID that AWS does not have, and the same ID twice" {
    try expect_read("book-id:3 1=b-1@1 book-id:3 0=b-2@0 2=b-2@0 ", &.{ .{ .id = "b-2" }, .{ .id = "b-1" }, .{ .id = "b-2" } });
    try expect_read("book-id:1 b-9 book-id:1 b-9 ", &.{.{ .id = "b-9" }});
}

test "a resource needs the exact text of each tag" {
    const star: Tags = .{ .entries = &.{.{ .key = "team", .value = "a*" }} };
    try expect_read("tag:team:1 a* 0=b-0@0 tag:team:1 a* 0=b-2@0 ", &.{.{ .tags = star }});
    const both: Tags = .{ .entries = &.{ .{ .key = "team", .value = "ab" }, .{ .key = "stage", .value = "live" } } };
    try expect_read("tag:team:1 ab tag:stage:1 live 0=b-1@1 tag:team:1 ab tag:stage:1 live ", &.{.{ .tags = both }});
    // The backslash has a meaning in a filter.
    try expect_read("tag:team:1 a?b tag:team:1 a?b ", &.{.{ .tags = .{ .entries = &.{.{ .key = "team", .value = "a\\b" }} } }});
}

test "each selector has its own position" {
    try expect_read("book-id:1 b-0 1=b-0@0 book-id:1 b-0 vpc-id:1 v 0=b-0@0 0=b-1@1 vpc-id:1 v 0=b-2@0 2=b-0@0 2=b-1@1 2=b-2@0 ", &.{ .{ .vpc = "v" }, .{ .id = "b-0" }, .all });
}

test "more IDs than one request takes" {
    var selectors: [limits.filter_values_max + 1]Selector = @splat(.{ .id = "b-9" });
    selectors[limits.filter_values_max] = .{ .id = "b-1" };
    try expect_read("book-id:200 book-id:200 book-id:1 b-1 200=b-1@1 book-id:1 b-1 ", &selectors);
}
