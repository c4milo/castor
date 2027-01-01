//! Finds the elements of an answer that a program does not know.
//!
//! `Response.read` skips each element that the type of an answer leaves out. That is right for a program that wants a few
//! values. It is wrong for one that must say what it leaves out, because AWS adds elements to its answers.
const std = @import("std");
const limits = @import("limits.zig");
const stdx = @import("stdx");

const CpuFeatures = stdx.platform.CpuFeatures;
const xml = stdx.encoding.xml;

/// An element that the program knows.
pub const KnownElement = struct {
    /// The names from the resource to the element, such as `attachmentSet.vpcId`. A path leaves out `item`, the name that EC2
    /// gives each element of a list. It stands for the elements inside it too.
    path: []const u8,
    /// Null when the program knows each value. Otherwise, the one value that says nothing, such as `default`.
    default: ?[]const u8 = null,
};

/// An element with a value that the program does not know.
pub const UnknownElement = struct {
    /// The position of the resource in the list.
    index: usize,
    path: []const u8,
    /// The first `limits.unknown_value_bytes_max` bytes of the value.
    value: []const u8,
};

/// Gives each unknown element of the resources in the list `list` to `context.take(element)`. The texts of the element are
/// valid only during that call. `body` is an answer of EC2 without an error. An element without a value is not given,
/// because nothing is set there.
pub fn find(body: []const u8, list: []const u8, known: []const KnownElement, features: CpuFeatures, context: anytype) !void {
    var storage: xml.Storage(limits.response_xml) = undefined;
    var parser: xml.Parser = .init(storage.memory(), .{ .features = features, .allow_doctype = false });
    parser.set_input(body);
    var search: Search = .{ .list = list, .known = known };
    while (try parser.next()) |event| switch (event) {
        .start_element => |tag| if (!try search.open(tag.name.local(), parser.depth())) parser.skip(),
        .text => |text| search.add_text(text),
        // The parser has left the element already.
        .end_element => if (search.close(parser.depth() + 1)) |element| try context.take(element),
        else => {},
    };
    if (!search.has_list) return error.MissingList;
}

/// The root element has the depth 1.
const list_depth = 2;
const resource_depth = 3;

const Search = struct {
    list: []const u8,
    known: []const KnownElement,
    has_list: bool = false,
    index: usize = 0,
    /// The path of the innermost open element.
    path: [limits.unknown_path_bytes_max]u8 = undefined,
    path_len: usize = 0,
    /// Where the path of each open element ends. The first is that of the resource.
    ends: [limits.response_xml.depth]usize = undefined,
    ends_len: usize = 0,
    value: [limits.unknown_value_bytes_max]u8 = undefined,
    value_len: usize = 0,
    /// Whether the last tag was a start tag, so that the next end tag ends an element with no other inside.
    is_leaf: bool = false,
    /// Whether the program knows the whole element, and the parser skips to its end.
    is_known: bool = false,

    /// Starts an element at this depth, and returns whether to look inside it.
    fn open(search: *Search, name: []const u8, depth: usize) error{PathTooLong}!bool {
        if (depth > resource_depth) return search.enter(name);
        if (depth != list_depth) return true;
        const is_list = std.mem.eql(u8, name, search.list);
        search.has_list = search.has_list or is_list;
        return is_list;
    }

    /// Ends an element at this depth, and returns it when the program does not know its value.
    fn close(search: *Search, depth: usize) ?UnknownElement {
        if (depth > resource_depth) return search.leave();
        search.index += @intFromBool(depth == resource_depth);
        return null;
    }

    fn enter(search: *Search, name: []const u8) error{PathTooLong}!bool {
        search.ends[search.ends_len] = search.path_len;
        search.ends_len += 1;
        search.value_len = 0;
        search.is_leaf = true;
        if (!std.mem.eql(u8, name, "item")) try search.append_name(name);
        search.is_known = if (search.find_known()) |element| element.default == null else false;
        return !search.is_known;
    }

    fn append_name(search: *Search, name: []const u8) error{PathTooLong}!void {
        const separator = if (search.path_len > 0) "." else "";
        const written = std.fmt.bufPrint(search.path[search.path_len..], "{s}{s}", .{ separator, name }) catch return error.PathTooLong;
        search.path_len += written.len;
    }

    fn add_text(search: *Search, text: []const u8) void {
        const len = @min(text.len, search.value.len - search.value_len);
        @memcpy(search.value[search.value_len..][0..len], text[0..len]);
        search.value_len += len;
    }

    fn leave(search: *Search) ?UnknownElement {
        const element: UnknownElement = .{ .index = search.index, .path = search.path[0..search.path_len], .value = std.mem.trim(u8, search.value[0..search.value_len], " \t\r\n") };
        const is_unknown = search.is_leaf and !search.is_known and element.value.len > 0 and !search.has_default(element.value);
        search.ends_len -= 1;
        search.path_len = search.ends[search.ends_len];
        search.is_leaf = false;
        search.is_known = false;
        return if (is_unknown) element else null;
    }

    fn has_default(search: *const Search, value: []const u8) bool {
        const element = search.find_known() orelse return false;
        return std.mem.eql(u8, element.default orelse return false, value);
    }

    fn find_known(search: *const Search) ?KnownElement {
        for (search.known) |element| {
            if (std.mem.eql(u8, element.path, search.path[0..search.path_len])) return element;
        }
        return null;
    }
};

/// Writes each unknown element on a line.
const Log = struct {
    writer: *std.Io.Writer,

    fn take(log: Log, element: UnknownElement) !void {
        try log.writer.print("{d} {s}={s}\n", .{ element.index, element.path, element.value });
    }
};

fn expect_unknown(expected: []const u8, known: []const KnownElement, comptime items: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const body = "<DescribeVpcsResponse xmlns=\"urn:ec2\"><requestId>r</requestId><vpcSet>" ++ items ++ "</vpcSet><nextToken>t</nextToken></DescribeVpcsResponse>";
    try find(body, "vpcSet", known, .detect(), Log{ .writer = &writer });
    try std.testing.expectEqualStrings(expected, writer.buffered());
}

test "an element that the program does not know has its resource, its path and its value" {
    const known = [_]KnownElement{ .{ .path = "vpcId" }, .{ .path = "tagSet" } };
    try expect_unknown("1 encryption.mode=enforced\n1 newSetting=a&b\n", &known, "<item><vpcId>vpc-1</vpcId></item>" ++
        "<item><vpcId>vpc-2</vpcId><encryption><mode>enforced</mode></encryption><newSetting>a&amp;b</newSetting><tagSet><item><key>k</key></item></tagSet></item>");
}

test "a default value says nothing, and another one does" {
    const known = [_]KnownElement{.{ .path = "instanceTenancy", .default = "default" }};
    try expect_unknown("1 instanceTenancy=dedicated\n", &known, "<item><instanceTenancy>default</instanceTenancy></item><item><instanceTenancy>dedicated</instanceTenancy></item>");
}

test "a path goes through the elements of a list" {
    const known = [_]KnownElement{.{ .path = "attachmentSet.vpcId" }};
    try expect_unknown("0 attachmentSet.zone=a\n0 attachmentSet.zone=b\n", &known, "<item><attachmentSet><item><vpcId>v</vpcId><zone>a</zone></item><item><zone>b</zone></item></attachmentSet></item>");
}

test "an element without a value is not given" {
    try expect_unknown("", &.{}, "<item><a/><b></b><c>\n  </c><d><e/></d></item>");
    try expect_unknown("", &.{}, "");
}

test "a long value is cut" {
    const long = "x" ** (limits.unknown_value_bytes_max + 10);
    try expect_unknown("0 a=" ++ "x" ** limits.unknown_value_bytes_max ++ "\n", &.{}, "<item><a>" ++ long ++ "</a></item>");
}

test "an answer without the list, and a path that is too long, are errors" {
    var writer: std.Io.Writer = .fixed(&.{});
    const log: Log = .{ .writer = &writer };
    try std.testing.expectError(error.MissingList, find("<R><subnetSet/></R>", "vpcSet", &.{}, .detect(), log));
    const name = "n" ** (limits.unknown_path_bytes_max + 1);
    try std.testing.expectError(error.PathTooLong, find("<R><vpcSet><item><" ++ name ++ "/></item></vpcSet></R>", "vpcSet", &.{}, .detect(), log));
}
