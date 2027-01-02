//! The state of `castor apply`: a folder, a bucket, or none. It has the lock of the project, and the creates of earlier runs.
const std = @import("std");
const aws_commands = @import("aws_commands.zig");
const AwsClient = @import("io").aws_client.AwsClient;
const BucketState = @import("io").bucket_state.BucketState;
const castor = @import("castor");
const source_files = @import("io").source_files;
const state_folder = @import("io").state_folder;
const stop_signals = @import("stop_signals.zig");

const OpenCreates = castor.open_creates.OpenCreates;
const StateFolder = state_folder.StateFolder;
const Writer = std.Io.Writer;

const lock_lost_minutes = castor.limits.lock_lost_seconds / 60;

/// It must not move after `open`.
pub const ApplyState = struct {
    inputs: aws_commands.Inputs,
    place: Place,
    /// A copy, because castor can run the files again, and they can then fail before they name the project.
    project: []const u8 = "",
    open_creates: ?OpenCreates = null,
    is_comparing: bool = true,

    const Place = union(enum) { none, folder: StateFolder, bucket: BucketState };

    /// Takes the lock of a folder. Returns false after it has printed why castor cannot use the state.
    pub fn open(state: *ApplyState, inputs: aws_commands.Inputs) !bool {
        state.* = .{ .inputs = inputs, .place = .none };
        if (inputs.file_run.configuration.resources.project) |project| state.project = try inputs.init.arena.allocator().dupe(u8, project.name);
        const path = switch (state.setting() orelse return true) {
            .folder => |folder| folder.path,
            .bucket => return true,
        };
        state.place = .{ .folder = StateFolder.open(inputs.init.io, inputs.root.path, path, state.project) catch |err| return state.refuse(err) };
        return true;
    }

    /// Takes the lock of a bucket, which needs the credentials of the client. The client must live as long as the lock.
    pub fn open_bucket(state: *ApplyState, client: *AwsClient) !bool {
        const bucket = switch (state.setting() orelse return true) {
            .folder => return true,
            .bucket => |bucket| bucket,
        };
        const init = state.inputs.init;
        const resources = &state.inputs.file_run.configuration.resources;
        const region = resources.get(bucket.region);
        var random: [castor.state_lock.run_id_len]u8 = undefined;
        try init.io.randomSecure(&random);
        state.place = .{ .bucket = undefined };
        try state.place.bucket.init(.{
            .arena = init.arena.allocator(),
            .gpa = init.gpa,
            .io = init.io,
            .crypto = state.inputs.crypto,
            .aws = client,
            .account = resources.get(region.account),
            .region = region.name,
            .bucket = bucket.name,
            .prefix = bucket.prefix,
            .project = state.project,
            .run = std.fmt.bytesToHex(random, .lower),
        });
        state.place.bucket.open(init.arena.allocator(), Waiting{ .state = state }) catch |err| {
            defer state.place = .none;
            defer state.place.bucket.deinit();
            return state.refuse(err);
        };
        // Without this, Ctrl-C would end castor with the lock, and the next run would wait until the lock is old.
        if (state.inputs.reporter.json == null) stop_signals.text = std.fmt.comptimePrint("castor: stopping after the answer of AWS. Ctrl-C again ends it at once, and the next castor apply then waits for {d} minutes\n", .{lock_lost_minutes});
        stop_signals.handle();
        client.before_call = .{ .context = state, .run = keep };
        return true;
    }

    /// The words while castor looks whether another run still works.
    const Waiting = struct {
        state: *const ApplyState,

        pub fn run(waiting: Waiting) void {
            std.debug.print("castor: the project {s} has the lock of another castor apply. castor looks for up to {d} minutes whether that run still works, and goes on when it does not\n", .{ waiting.state.project, lock_lost_minutes });
        }
    };

    fn keep(context: *anyopaque) void {
        const state: *ApplyState = @ptrCast(@alignCast(context));
        state.place.bucket.keep();
        if (!state.is_comparing or !stop_signals.came()) return;
        // Nothing has changed at AWS yet.
        state.free();
        _ = state.inputs.reporter.refuse_command("a signal stopped it during the comparison. It created nothing") catch {};
        if (state.inputs.reporter.json) |json| json.writer.flush() catch {};
        std.process.exit(1);
    }

    /// From now on, a signal does not end castor, because it must write down what it created.
    pub fn end_comparison(state: *ApplyState) void {
        state.is_comparing = false;
    }

    /// Frees the lock of a bucket, and closes its connection.
    pub fn free(state: *ApplyState) void {
        if (state.place != .bucket) return;
        // After `error.Locked`, another run has the lock already.
        state.place.bucket.free() catch |err| if (err != error.Locked) {
            std.debug.print("castor: could not free the lock of the project {s} in the bucket. The next castor apply waits for {d} minutes\n", .{ state.project, lock_lost_minutes });
        };
        state.place.bucket.deinit();
        state.place = .none;
    }

    /// Frees the lock of a folder.
    pub fn close(state: *ApplyState) void {
        if (state.place == .folder) state.place.folder.close();
        state.* = undefined;
    }

    /// Reads the creates of earlier runs. `started_s` is from before the comparison. Returns false after it has printed why castor cannot
    /// use them.
    pub fn read_creates(state: *ApplyState, started_s: u64) !bool {
        const store, const text = switch (state.place) {
            .none => return true,
            .folder => |*folder| .{ folder.store(), folder.read(state.inputs.init.arena.allocator()) catch |err| return state.refuse(err) },
            .bucket => |*bucket| .{ bucket.store(), bucket.text },
        };
        state.open_creates = OpenCreates.init(state.inputs.init.gpa, &state.inputs.file_run.configuration.resources, store, text, started_s) catch |err| return state.refuse(err);
        return true;
    }

    /// In seconds since 1970. For a bucket, it is the clock of S3, because the next run can be on another computer.
    pub fn now_s(state: *const ApplyState) u64 {
        return if (state.place == .bucket) state.place.bucket.now_s() else state_folder.unix_s(state.inputs.init.io);
    }

    fn setting(state: *const ApplyState) ?castor.StateSetting {
        return (state.inputs.file_run.configuration.resources.project orelse return null).state;
    }

    fn refuse(state: *const ApplyState, err: anyerror) !bool {
        var buffer: [1024]u8 = undefined;
        var reason: Writer = .fixed(&buffer);
        if (err == error.Locked) {
            reason.print("another castor apply works on the project {s}. Wait until it ends, and then run castor apply again", .{state.project}) catch {};
        } else (switch (state.setting().?) {
            .folder => |folder| state.write_folder_reason(&reason, folder.path, err),
            .bucket => |bucket| state.write_bucket_reason(&reason, bucket.name, bucket.prefix, err),
        }) catch {};
        return state.inputs.reporter.refuse_command(reason.buffered());
    }

    fn write_folder_reason(state: *const ApplyState, writer: *Writer, path: []const u8, err: anyerror) Writer.Error!void {
        const visible_path: castor.VisibleText = .{ .text = path };
        return switch (err) {
            error.InvalidState => writer.print("the file {f}/projects/{s}/creates.json is not a state of castor. Wait until 3 minutes after the last castor apply, and then delete it", .{ visible_path, state.project }),
            error.NewerState => writer.print("a newer version of castor wrote the state in {f}. Use that version", .{visible_path}),
            error.SymLinkLoop, error.NotDir => writer.print("a part of the path of the state folder {f} is a symbolic link or a file, and castor takes only folders", .{visible_path}),
            else => writer.print("castor cannot use the state folder {f}: {s}", .{ visible_path, source_files.reason(err) }),
        };
    }

    fn write_bucket_reason(state: *const ApplyState, writer: *Writer, bucket: []const u8, prefix: []const u8, err: anyerror) Writer.Error!void {
        switch (err) {
            error.InvalidState => return writer.print("the objects at {s}/projects/{s}/ in the bucket {s} are not a state of castor. Wait until 3 minutes after the last castor apply, and then delete them", .{ prefix, state.project, bucket }),
            error.NewerState => return writer.print("a newer version of castor wrote the state in the bucket {s}. Use that version", .{bucket}),
            error.Refused => {},
            else => return writer.print("castor cannot use the bucket {s} of the state: {s}", .{ bucket, switch (err) {
                error.NoAnswer => "S3 gave no answer that castor can use. Try again later",
                error.ConnectionFailed => "castor could not get credentials for its account",
                else => "the answer is not one of S3. Check that AWS_ENDPOINT_URL is the URL of the emulator",
            } }),
        }
        try state.place.bucket.client.write_refusal(writer);
    }
};
