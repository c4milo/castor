//! Creates the resources that AWS does not have yet, one step at a time. `src/apply/` says when each step runs.
//!
//! castor does not know whether AWS did the work of a request that got no answer. AWS can make a second resource when such a create
//! goes out again, so castor never repeats it. It looks for the resource with the tags of castor, and then says what it knows.
const std = @import("std");
const arguments_digest = @import("../../arguments_digest.zig");
const aws = @import("aws");
const checks = @import("checks.zig");
const comparison_module = @import("comparison.zig");
const DiskSource = @import("disk_source.zig").DiskSource;
pub const disk_block_bytes = @import("disk_source.zig").block_bytes;
const image_creation = @import("image_creation.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network_creation = @import("network_creation.zig");
const open_creates = @import("../../open_creates.zig");
const readiness = @import("creation_readiness.zig");
const resource_list = @import("../resource_list.zig");
const resource_reader = @import("resource_reader.zig");
const resource_state = @import("resource_state.zig");
const SourcePath = @import("../source_path.zig").SourcePath;
const stdx = @import("stdx");

const ec2 = aws.ec2;
const ResourceList = resource_list.ResourceList;
const Tags = @import("../scope.zig").Tags;

/// The types that castor can create.
const types = .{ network_creation.Vpc, network_creation.Subnet, network_creation.InternetGateway, network_creation.VpcGatewayAttachment, network_creation.Eip, network_creation.NatGateway, image_creation.EbsSnapshot, image_creation.Image };

/// `void` for a type that castor cannot create yet.
fn CreationOf(comptime Declared: type) type {
    for (types) |Type| {
        if (Type.Declared == Declared) return Type;
    }
    return void;
}

/// What castor cannot create yet: the words after the name of the function, such as `with vpn_gateway`. They are empty when it is the
/// whole type. Null when castor can create the resource.
pub fn refusal_of(resource: resource_list.Resource) ?[]const u8 {
    switch (resource) {
        inline else => |declared| {
            const Type = CreationOf(@TypeOf(declared));
            if (Type == void) return "";
            return if (@hasDecl(Type, "refusal")) Type.refusal(declared) else null;
        },
    }
}

/// Whether AWS needs minutes to make the resource.
pub fn is_slow(resource: resource_list.Resource) bool {
    switch (resource) {
        inline else => |declared| return is_slow_type(CreationOf(@TypeOf(declared))),
    }
}

pub fn is_slow_type(comptime Type: type) bool {
    return Type != void and @hasDecl(Type, "is_slow");
}

/// Whether the resource has arguments that the create cannot set.
pub fn needs_attributes(resource: resource_list.Resource) bool {
    switch (resource) {
        inline else => |declared| {
            const Type = CreationOf(@TypeOf(declared));
            return Type != void and @hasDecl(Type, "needs_attributes") and Type.needs_attributes(declared);
        },
    }
}

/// Why a request failed, in the words of the client.
pub const CallFailure = struct {
    /// The name of the error at AWS, such as `VpcLimitExceeded`. Empty when AWS gave none.
    code: []const u8 = "",
    message: []const u8,
    /// What a person can do. Empty when castor does not know.
    help: []const u8 = "",
    /// Whether AWS can have done the work.
    is_answer_lost: bool = false,
    /// Whether the same request can work later.
    can_pass: bool = false,
    /// Whether AWS did nothing because it got too many requests.
    is_throttled: bool = false,
    /// Whether each other request in the region would fail too, as with credentials that have expired.
    ends_region: bool = false,
};

/// Why castor did not finish a resource.
pub const Failure = struct {
    /// The name of the error at AWS, or empty.
    code: []const u8 = "",
    message: []const u8,
    /// What a person can do, or empty.
    help: []const u8 = "",
    /// Whether castor sends nothing more in the region.
    ends_region: bool = false,
};

/// What castor knows about a resource that it creates.
pub const Work = struct {
    step: Step = .create,
    is_created: bool = false,
    /// Whether an earlier run created it, and AWS was still making it when this run started.
    was_there: bool = false,
    /// Whether AWS could not make it, or somebody deleted it.
    is_gone: bool = false,
    /// Whether castor looked for it, and found one with another tag `castor:source`.
    has_other_source: bool = false,
    /// Whether AWS refused the last request because it got too many.
    is_throttled: bool = false,
    /// Why castor does not know whether AWS made the resource.
    lost_answer: ?Failure = null,
    /// When an earlier run sent the create, in seconds since 1970. castor looks for the resource, and creates it only after AWS has had
    /// the time to show it. Null when no create is open.
    earlier_create_s: ?u64 = null,
    /// When castor stops waiting for the result of this step. Null until the first wait.
    step_deadline_ms: ?u64 = null,
    /// When castor stops repeating a request that fails. Null after an answer.
    error_deadline_ms: ?u64 = null,
    /// How far the upload is. Null until the first block, and for a type without an upload.
    upload: ?image_creation.Upload = null,
    failure: ?Failure = null,
};

/// What castor does for a new resource, in this order.
pub const Step = enum { create, upload, wait_until_ready, set_attributes };

pub const Error = error{
    /// The step must run again later.
    NotReady,
    /// castor ends the resource. The `Work` has the reason, or none when castor sends nothing more in the region.
    Failed,
};

/// A `Creator` without the type of its client.
pub const Worker = struct {
    context: *anyopaque,
    /// Calls `do_step` of this file.
    do_step: *const fn (context: *anyopaque, index: usize) Error!bool,
};

/// What each new resource gets from castor.
pub const New = struct {
    tags: []const ec2.Tag,
    /// It is the same when the client sends the create again in one run, and another one in the next run. With an old token, AWS
    /// could answer with a resource that somebody has deleted.
    client_token: []const u8,

    pub fn tags_for(new: *const New, resource_type: ec2.ResourceType) ec2.TagSpecification {
        return .{ .resource_type = resource_type, .tags = new.tags };
    }
};

/// The bytes of a random number that is another one in each run.
pub const run_id_len = 16;

/// What castor knows about all the creates of a run.
pub const WorkList = struct {
    /// One for each resource of the files.
    works: []Work,
    /// One for each region of the files: whether castor sends nothing more there.
    ended_regions: []bool,
    run_id: [run_id_len]u8,
    /// The time of the current step.
    now_ms: u64 = 0,
    /// Null when the project has no state.
    open_creates: ?*open_creates.OpenCreates = null,
    /// Gives the disks of the snapshots. Null when castor creates none.
    disks: ?DiskSource = null,

    pub fn init(gpa: std.mem.Allocator, resources: *const ResourceList, run_id: [run_id_len]u8) std.mem.Allocator.Error!WorkList {
        const works = try gpa.alloc(Work, resources.entries.items.len);
        errdefer gpa.free(works);
        @memset(works, .{});
        const ended_regions = try gpa.alloc(bool, resources.providers.aws.regions.items.len);
        @memset(ended_regions, false);
        return .{ .works = works, .ended_regions = ended_regions, .run_id = run_id };
    }

    pub fn deinit(work_list: *WorkList, gpa: std.mem.Allocator) void {
        gpa.free(work_list.works);
        gpa.free(work_list.ended_regions);
        work_list.* = undefined;
    }

    /// Whether the deadline has passed. The first call sets it.
    pub fn is_late(work_list: *const WorkList, deadline_ms: *?u64, seconds_max: u64) bool {
        if (deadline_ms.* == null) deadline_ms.* = work_list.now_ms + seconds_max * 1000;
        return work_list.now_ms >= deadline_ms.*.?;
    }
};

/// Sends the requests. `Client` is a pointer to a type with the method `call`, as `Comparison.run` needs it, and with these:
///
/// - `fn explain_failure(client, err) CallFailure`: why the last call failed. The texts are valid until the next call.
/// - `fn visible_text(client, text) []const u8`: a text of the last answer, or another one when it has a credential.
/// - `fn write_before_send(client, next_create: ?NextCreate) void`: calls `NextCreate.write` before each attempt of the next calls.
pub fn Creator(comptime Client: type) type {
    return struct {
        /// The comparison that found out what is missing. Each new resource gets its ID there.
        reader: comparison_module.Reader(Client),
        crypto: stdx.crypto.Context,
        work_list: *WorkList,

        const Self = @This();

        /// `creator` must not move after it.
        pub fn worker(creator: *Self) Worker {
            return .{ .context = creator, .do_step = do_erased };
        }

        fn do_erased(context: *anyopaque, index: usize) Error!bool {
            const creator: *Self = @ptrCast(@alignCast(context));
            return do_step(creator, index);
        }

        /// Sends a request for a resource, and keeps its answer until the next one.
        pub fn send(creator: *Self, declared: anytype, operation: anytype) !@TypeOf(operation).Output {
            return creator.reader.call(creator.reader.region_of(declared), operation, creator.reader.comparison.resource_answer);
        }

        /// The ID of a resource that is ready, because castor creates what needs it only after it.
        pub fn id_of(creator: *const Self, handle: anytype) []const u8 {
            return creator.reader.id_of(handle).?;
        }

        pub fn own_id(creator: *const Self, index: usize) []const u8 {
            return creator.reader.comparison.states.items[index].found.id.?;
        }

        fn set_created(creator: *Self, index: usize, id: ?[]const u8) !void {
            const comparison = creator.reader.comparison;
            const work = &creator.work_list.works[index];
            // First this, because AWS has the resource whatever comes next.
            work.is_created = true;
            work.lost_answer = null;
            comparison.states.items[index] = .{ .found = .{ .id = if (id) |text| try comparison.copy(text) else null, .differences = &.{} } };
        }

        /// Copies the words, because the next answer replaces them.
        pub fn keep(creator: *Self, failure: CallFailure) Failure {
            return .{
                .code = creator.reader.keep(failure.code) catch "",
                .message = creator.reader.keep(failure.message) catch "castor has no memory for the message of AWS",
                .help = creator.reader.keep(failure.help) catch "",
                .ends_region = failure.ends_region,
            };
        }
    };
}

/// Does the current step of a resource, and blocks until AWS has answered. Returns whether it was the last step.
fn do_step(creator: anytype, index: usize) Error!bool {
    const work = &creator.work_list.works[index];
    work.is_throttled = false;
    var has_upload = false;
    switch (creator.reader.resources.entries.items[index].resource) {
        inline else => |declared| {
            const Type = CreationOf(@TypeOf(declared));
            // `refusal_of` refused each other type before the run.
            if (Type == void) unreachable;
            has_upload = @hasDecl(Type, "upload");
            if (creator.work_list.ended_regions[creator.reader.region_of(declared).index]) return error.Failed;
            if (!try do_typed_step(creator, Type, declared, work.step, index)) {
                // The last request worked.
                work.step_deadline_ms = null;
                work.error_deadline_ms = null;
                return false;
            }
        },
    }
    work.step_deadline_ms = null;
    work.error_deadline_ms = null;
    work.step = switch (work.step) {
        .create => if (has_upload) .upload else .wait_until_ready,
        .upload => .wait_until_ready,
        .wait_until_ready => .set_attributes,
        .set_attributes => return true,
    };
    return false;
}

fn do_typed_step(creator: anytype, comptime Type: type, declared: Type.Declared, step: Step, index: usize) Error!bool {
    switch (step) {
        .create => try create(creator, Type, declared, index),
        .upload => {
            if (!@hasDecl(Type, "upload")) unreachable;
            return Type.upload(creator, declared, creator.own_id(index), &creator.work_list.works[index]) catch |err| after_upload_error(creator, Type, declared, index, err);
        },
        .wait_until_ready => try readiness.wait_until_ready(creator, Type, declared, index),
        .set_attributes => if (@hasDecl(Type, "set_attributes")) {
            Type.set_attributes(creator, declared, creator.own_id(index)) catch |err| return wait_or_fail(creator, index, err);
        },
    }
    return true;
}

/// AWS refuses the end of an upload, and each block, when an earlier request has ended the upload already. Its answer can have got lost,
/// or an earlier run can have sent it. So castor looks at the state, and returns whether the upload is complete.
fn after_upload_error(creator: anytype, comptime Type: type, declared: Type.Declared, index: usize, err: anyerror) Error!bool {
    const work = &creator.work_list.works[index];
    if (own_failure(creator, err)) |failure| return fail(work, failure);
    const failure = creator.reader.client.explain_failure(err);
    const is_refused = std.mem.eql(u8, failure.code, "ConflictException") or std.mem.eql(u8, failure.code, "ValidationException");
    if (!is_refused or !can_have_ended(work)) return wait_or_fail(creator, index, err);
    // The next answer replaces the words.
    const kept = creator.keep(failure);
    switch (readiness.find(creator, Type, declared, index) catch |other| return wait_or_fail(creator, index, other)) {
        .available => return true,
        .gone => |gone| {
            work.is_gone = true;
            return fail(work, gone);
        },
        .pending => {
            // AWS answered, so the short limit for an error that can pass starts again.
            work.error_deadline_ms = null;
            return if (creator.work_list.is_late(&work.step_deadline_ms, limits.ready_seconds_max)) fail(work, kept) else error.NotReady;
        },
    }
}

/// Whether a request that castor or an earlier run sent can have ended the upload.
pub fn can_have_ended(work: *const Work) bool {
    return work.was_there or (work.upload != null and work.upload.?.sent == work.upload.?.total);
}

/// The words for an error of castor itself. AWS did not get the request.
fn own_failure(creator: anytype, err: anyerror) ?Failure {
    return switch (err) {
        error.StateNotWritten => .{ .message = "castor could not write its state, so it did not send the create", .help = "Look at the free space and the permissions of the folder of LocalState" },
        error.KeysChanged => .{ .message = "the file of uefi_data changed while castor ran, so castor did not register the AMI", .help = "Run castor apply again" },
        error.DiskRefused => {
            const disks = creator.work_list.disks.?;
            return creator.keep(.{ .message = disks.refusal(disks.context) });
        },
        else => null,
    };
}

fn create(creator: anytype, comptime Type: type, declared: Type.Declared, index: usize) Error!void {
    const work = &creator.work_list.works[index];
    if (work.is_created) return;
    if (work.lost_answer != null) return find_lost(creator, Type, declared, index);
    if (work.earlier_create_s != null and try find_earlier(creator, Type, declared, index)) return;
    send_create(creator, Type, declared, index) catch |err| {
        if (own_failure(creator, err)) |failure| return fail(work, failure);
        const failure = creator.reader.client.explain_failure(err);
        // Without a lost answer, AWS did nothing. With `is_created`, castor failed after the answer.
        if (!failure.is_answer_lost or work.is_created) return wait_or_fail(creator, index, err);
        work.lost_answer = creator.keep(failure);
        // AWS can have got the request only at the end of the wait for the answer. The text already has the create with an earlier time.
        if (creator.work_list.open_creates) |creates| creates.open(index) catch {};
        // castor still asks AWS for the resource, and a request that works shows that the others can work too.
        work.lost_answer.?.ends_region = false;
        work.error_deadline_ms = null;
        return error.NotReady;
    };
}

fn send_create(creator: anytype, comptime Type: type, declared: Type.Declared, index: usize) !void {
    const source = source_of(creator, index);
    const token = client_token(creator.work_list.run_id, @intCast(index));
    var tags: [new_tags_max]ec2.Tag = undefined;
    const new: New = .{
        .tags = if (@hasField(Type.Declared, "tags")) all_tags(creator.reader.resources, &tags, declared, &source) else &.{},
        .client_token = &token,
    };
    const client = creator.reader.client;
    if (creator.work_list.open_creates) |creates| client.write_before_send(.{ .creates = creates, .index = index });
    defer client.write_before_send(null);
    const id = try Type.create(creator, declared, &new);
    try creator.set_created(index, if (@TypeOf(id) == void) null else id);
}

/// The value of the tag `castor:source`.
fn source_of(creator: anytype, index: usize) SourcePath.TagValue {
    return creator.reader.comparison.source_path.?.tag_value(arguments_digest.of(creator.crypto, creator.reader.resources, index));
}

const castor_tags_len = 3;
const new_tags_max = limits.tags_max + castor_tags_len;

/// The tags of the files, and those of castor.
fn all_tags(resources: *const ResourceList, tags: *[new_tags_max]ec2.Tag, declared: anytype, source: []const u8) []const ec2.Tag {
    const given: Tags = declared.tags;
    for (given.entries, tags[0..given.entries.len]) |tag, *new| new.* = .{ .key = tag.key, .value = tag.value };
    tags[given.entries.len..][0..castor_tags_len].* = .{
        .{ .key = checks.castor_project_tag, .value = resources.project.?.name },
        .{ .key = checks.castor_name_tag, .value = declared.name },
        .{ .key = checks.castor_source_tag, .value = source },
    };
    return tags[0 .. given.entries.len + castor_tags_len];
}

/// AWS takes 64 characters at most. The position tells two resources of a run apart.
fn client_token(run_id: [run_id_len]u8, index: u32) [2 * (run_id_len + @sizeOf(u32))]u8 {
    return std.fmt.bytesToHex(run_id ++ std.mem.toBytes(index), .lower);
}

/// Looks for the resource of a create of an earlier run. Returns whether AWS has it.
fn find_earlier(creator: anytype, comptime Type: type, declared: Type.Declared, index: usize) Error!bool {
    const work = &creator.work_list.works[index];
    // The time before the request, because AWS can answer a long time after it has looked.
    const asked_s = creator.work_list.open_creates.?.now_s();
    // The clock of the computer can have gone back.
    work.earlier_create_s = @min(work.earlier_create_s.?, asked_s);
    const is_found = find(creator, Type, declared, index) catch |err| return refuse_source(work, err) orelse wait_or_fail(creator, index, err);
    work.error_deadline_ms = null;
    work.was_there = is_found;
    if (!is_found and !open_creates.is_over(work.earlier_create_s.?, asked_s)) return error.NotReady;
    work.earlier_create_s = null;
    return is_found;
}

/// Looks for the resource of a create without an answer.
fn find_lost(creator: anytype, comptime Type: type, declared: Type.Declared, index: usize) Error!void {
    const work = &creator.work_list.works[index];
    const is_found = find(creator, Type, declared, index) catch |err| return refuse_source(work, err) orelse wait_or_fail(creator, index, err);
    work.error_deadline_ms = null;
    if (is_found) return;
    if (!creator.work_list.is_late(&work.step_deadline_ms, limits.visible_seconds_max)) return error.NotReady;
    return fail(work, work.lost_answer.?);
}

/// Ends a resource that is not the one that castor would create. Null after another error.
fn refuse_source(work: *Work, err: anyerror) ?Error {
    if (err != error.OtherSource) return null;
    work.has_other_source = true;
    return fail(work, .{ .message = "Another run created it from another file or with other arguments", .help = "Run castor apply again in some minutes, which compares it" });
}

fn find(creator: anytype, comptime Type: type, declared: Type.Declared, index: usize) !bool {
    if (!@hasDecl(Type, "Kind")) {
        if (!try Type.find(creator, declared)) return false;
        try creator.set_created(index, null);
        return true;
    }
    const source = source_of(creator, index);
    const Page = struct {
        reader: @TypeOf(creator.reader),
        source: []const u8,
        id: ?[]const u8 = null,

        pub fn take(page: *@This(), match: anytype) !void {
            if (resource_state.is_gone(Type.Kind, match.actual)) return;
            const actual = resource_reader.find_tag(resource_reader.tags_of(Type.Kind, match.actual), checks.castor_source_tag) orelse "";
            // castor compares no arguments here, and the tag has a digest of them.
            if (!std.mem.eql(u8, actual, page.source)) return error.OtherSource;
            page.id = try page.reader.keep(@field(match.actual, Type.Kind.id));
        }
    };
    var page: Page = .{ .reader = creator.reader, .source = &source };
    const tags: Tags = .{ .entries = &.{
        .{ .key = checks.castor_project_tag, .value = creator.reader.resources.project.?.name },
        .{ .key = checks.castor_name_tag, .value = declared.name },
    } };
    try resource_reader.read(creator.reader, Type.Kind, creator.reader.region_of(declared), &.{.{ .tags = tags }}, &page);
    try creator.set_created(index, page.id orelse return false);
    return true;
}

/// Waits after an error that can pass: AWS does not show a new resource at once, it can get too many requests, and a request can get
/// no answer.
pub fn wait_or_fail(creator: anytype, index: usize, err: anyerror) Error {
    const work = &creator.work_list.works[index];
    const failure = creator.reader.client.explain_failure(err);
    work.is_throttled = failure.is_throttled;
    const can_pass = failure.can_pass or std.mem.endsWith(u8, failure.code, "NotFound") or std.mem.eql(u8, failure.code, "ResourceNotFoundException");
    if (can_pass and !creator.work_list.is_late(&work.error_deadline_ms, limits.visible_seconds_max)) return error.NotReady;
    if (failure.ends_region) end_region(creator, index);
    return fail(work, creator.keep(failure));
}

fn end_region(creator: anytype, index: usize) void {
    switch (creator.reader.resources.entries.items[index].resource) {
        inline else => |declared| {
            if (CreationOf(@TypeOf(declared)) == void) unreachable;
            creator.work_list.ended_regions[creator.reader.region_of(declared).index] = true;
        },
    }
}

pub fn fail(work: *Work, failure: Failure) error{Failed} {
    work.failure = failure;
    return error.Failed;
}

test "two resources of a run have different client tokens" {
    const token = client_token(@splat(7), 1);
    try std.testing.expect(token.len <= 64);
    try std.testing.expect(!std.mem.eql(u8, &token, &client_token(@splat(7), 2)));
}
