//! The creates that castor sent, and whose result it may not know after a crash. castor writes each one down before it sends the
//! request. In the next run, castor then looks for the resource, and does not create a second one.
//!
//! It is never the truth about a resource: the provider says what exists. It does no I/O, so `src/io/` gives it the text.
const std = @import("std");
const limits = @import("limits.zig");
const resource_label = @import("resource_label.zig");
const resource_module = @import("resources/resource.zig");
const ResourceList = @import("resources/resource_list.zig").ResourceList;

const Allocator = std.mem.Allocator;

/// castor refuses a file with a larger number, because a newer castor wrote it.
const format = 1;

/// A create in the file.
const Entry = struct {
    /// Such as `aws.vpc web`.
    resource: []const u8,
    /// The ID of the AWS account.
    account: []const u8,
    region: []const u8,
    /// In seconds since 1970.
    sent_at: u64,

    fn is_same(entry: Entry, other: Entry) bool {
        return std.mem.eql(u8, entry.resource, other.resource) and std.mem.eql(u8, entry.account, other.account) and std.mem.eql(u8, entry.region, other.region);
    }
};

const Document = struct {
    format: u64,
    /// The run that wrote it, for a state in a bucket. Without it, two runs could write the same text, and the bucket could not tell a late
    /// write of the old run.
    run: ?[]const u8 = null,
    open_creates: []const Entry,
};

/// Keeps the text, and has the clock for it.
pub const Store = struct {
    context: *anyopaque,
    /// The text is complete on the disk when it returns.
    write: *const fn (context: *anyopaque, text: []const u8) error{StateNotWritten}!void,
    /// The time in seconds since 1970.
    now_s: *const fn (context: *anyopaque) u64,
    /// What a person can do after `error.StateNotWritten`.
    help: *const fn (context: *anyopaque) []const u8,
    /// For `Document.run`.
    run: ?[]const u8 = null,
};

const empty_text = std.fmt.comptimePrint("{{\"format\":{d},\"open_creates\":[]}}", .{format});

/// The same text of another run. It is in `buffer`. An empty text is one without creates.
pub fn with_run(gpa: Allocator, buffer: []u8, text: []const u8, run: []const u8) OpenCreates.InitError![]const u8 {
    const parsed = try parse(gpa, if (text.len > 0) text else empty_text);
    defer parsed.deinit();
    var writer: std.Io.Writer = .fixed(buffer);
    write_document(&writer, .{ .format = format, .run = run, .open_creates = parsed.value.open_creates }) catch return error.InvalidState;
    return writer.buffered();
}

/// Whether the run wrote the text.
pub fn is_of_run(gpa: Allocator, text: []const u8, run: []const u8) bool {
    const parsed = parse(gpa, text) catch return false;
    defer parsed.deinit();
    return std.mem.eql(u8, parsed.value.run orelse return false, run);
}

fn write_document(writer: *std.Io.Writer, document: Document) !void {
    try std.json.Stringify.value(document, .{ .whitespace = .indent_2, .emit_null_optional_fields = false }, writer);
    try writer.writeByte('\n');
}

/// The create that the client sends next. The client calls `write` directly before each attempt, because it can wait for a long time
/// before that. AWS has had the time to show the resource only some minutes after the last attempt.
pub const NextCreate = struct {
    creates: *OpenCreates,
    index: usize,

    /// The client must not send the create after an error.
    pub fn write(create: NextCreate) error{StateNotWritten}!void {
        try create.creates.open(create.index);
    }
};

pub const OpenCreates = struct {
    resources: *const ResourceList,
    store: Store,
    /// One for each resource of the files: when castor sent its create, in seconds since 1970. Null when no create is open.
    sent_at: []?u64,
    /// The creates of resources that the files do not declare any more.
    others: []const Entry,
    parsed: std.json.Parsed(Document),
    buffer: []u8,

    pub const InitError = Allocator.Error || error{ InvalidState, NewerState };

    /// Reads the text of an earlier run, which is empty when there was none. castor forgets each create that AWS has had the time to
    /// show. `started_s` is the time before the comparison in seconds since 1970. With a later time, castor could forget a create whose
    /// resource AWS did not show in the comparison.
    pub fn init(gpa: Allocator, resources: *const ResourceList, store: Store, text: []const u8, started_s: u64) InitError!OpenCreates {
        const parsed = try parse(gpa, if (text.len > 0) text else empty_text);
        errdefer parsed.deinit();
        const sent_at = try gpa.alloc(?u64, resources.entries.items.len);
        errdefer gpa.free(sent_at);
        @memset(sent_at, null);
        const buffer = try gpa.alloc(u8, limits.state_bytes_max);
        errdefer gpa.free(buffer);
        const others = try parsed.arena.allocator().alloc(Entry, parsed.value.open_creates.len);
        var others_len: usize = 0;
        for (parsed.value.open_creates) |entry| {
            var kept = entry;
            // The clock of the computer can have gone back.
            kept.sent_at = @min(entry.sent_at, started_s);
            if (is_over(kept.sent_at, started_s)) continue;
            if (try find(resources, kept, buffer)) |index| {
                sent_at[index] = kept.sent_at;
                continue;
            }
            others[others_len] = kept;
            others_len += 1;
        }
        return .{ .resources = resources, .store = store, .sent_at = sent_at, .others = others[0..others_len], .parsed = parsed, .buffer = buffer };
    }

    pub fn deinit(creates: *OpenCreates, gpa: Allocator) void {
        gpa.free(creates.buffer);
        gpa.free(creates.sent_at);
        creates.parsed.deinit();
        creates.* = undefined;
    }

    pub fn now_s(creates: *const OpenCreates) u64 {
        return creates.store.now_s(creates.store.context);
    }

    /// What a person can do after `error.StateNotWritten`.
    pub fn help(creates: *const OpenCreates) []const u8 {
        return creates.store.help(creates.store.context);
    }

    /// Writes down that castor sends the create of a resource now.
    pub fn open(creates: *OpenCreates, index: usize) error{StateNotWritten}!void {
        for (0..limits.state_writes_max) |_| {
            const time_s = creates.now_s();
            creates.sent_at[index] = time_s;
            try creates.save();
            if (creates.now_s() -| time_s <= limits.state_write_seconds_max) return;
        }
        return error.StateNotWritten;
    }

    /// AWS has no resource of the create. The text has it after the next `open` or `save`. Until then it is only old: the next run looks
    /// for the resource for some minutes.
    pub fn close(creates: *OpenCreates, index: usize) void {
        creates.sent_at[index] = null;
    }

    pub fn save(creates: *OpenCreates) error{StateNotWritten}!void {
        var writer: std.Io.Writer = .fixed(creates.buffer);
        creates.write(&writer, creates.now_s()) catch return error.StateNotWritten;
        try creates.store.write(creates.store.context, writer.buffered());
    }

    fn write(creates: *const OpenCreates, writer: *std.Io.Writer, time_s: u64) !void {
        var json: std.json.Stringify = .{ .writer = writer, .options = .{ .whitespace = .indent_2 } };
        try json.beginObject();
        try json.objectField("format");
        try json.write(format);
        if (creates.store.run) |run| {
            try json.objectField("run");
            try json.write(run);
        }
        try json.objectField("open_creates");
        try json.beginArray();
        for (creates.others) |entry| if (!is_over(entry.sent_at, time_s)) try json.write(entry);
        for (creates.sent_at, 0..) |sent_at, index| {
            var name: [name_bytes_max]u8 = undefined;
            try json.write(try entry_of(creates.resources, index, sent_at orelse continue, &name));
        }
        try json.endArray();
        try json.endObject();
        try writer.writeByte('\n');
    }
};

/// For the name of a resource in the text. An attachment has the names of two resources.
const name_bytes_max = 4096;

/// Whether AWS has had the time to show the resource of a create.
pub fn is_over(sent_at: u64, now_s: u64) bool {
    return now_s -| sent_at >= limits.visible_seconds_max;
}

fn parse(gpa: Allocator, text: []const u8) OpenCreates.InitError!std.json.Parsed(Document) {
    // Another format can have other members.
    const version = std.json.parseFromSlice(struct { format: u64 }, gpa, text, .{ .ignore_unknown_fields = true }) catch |err| return refuse(err);
    defer version.deinit();
    if (version.value.format > format) return error.NewerState;
    return std.json.parseFromSlice(Document, gpa, text, .{ .allocate = .alloc_always }) catch |err| return refuse(err);
}

fn refuse(err: anyerror) OpenCreates.InitError {
    return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidState;
}

/// The position of the resource that the create was for. Null when the files do not declare it.
fn find(resources: *const ResourceList, entry: Entry, buffer: []u8) OpenCreates.InitError!?usize {
    for (0..resources.entries.items.len) |index| {
        // A resource of another provider has no region of AWS.
        const declared = entry_of(resources, index, 0, buffer) catch continue;
        if (entry.is_same(declared)) return index;
    }
    return null;
}

fn entry_of(resources: *const ResourceList, index: usize, sent_at: u64, buffer: []u8) !Entry {
    const location = switch (resources.entries.items[index].resource) {
        inline else => |declared| resource_module.place_of(resources, declared) orelse return error.NoPlace,
    };
    if (location != .aws) return error.NoPlace;
    var writer: std.Io.Writer = .fixed(buffer);
    try resource_label.write(resources, index, .plain(&writer));
    return .{
        .resource = writer.buffered(),
        .account = resources.get(location.aws.account).id,
        .region = if (location.aws.region) |region| resources.get(region).name else "",
        .sent_at = sent_at,
    };
}
