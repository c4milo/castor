//! Sends disks to the fake EBS and makes AMIs from them, and loses answers, refuses requests and stops on the way.
const std = @import("std");
const castor = @import("castor");
const fake = @import("fake");
const Reader = @import("image_files.zig").Reader;
const Run = @import("apply_support.zig").Run;
const State = @import("apply_support.zig").State;

const DiskSource = castor.DiskSource;
const Status = castor.apply.Status;
const testing = std.testing;

const source =
    \\production = aws.account(name = "production", id = "111122223333")
    \\region = aws.region(account = production, name = "us-east-1")
    \\files = oci_image(name = "web", files = {"/bin/web": "web"}, architecture = "arm64", entrypoint = ["/bin/web"])
    \\disk = disk_image(name = "web", image = files, kernel = "kernel", certificate = "certificate")
    \\snapshot = aws.ebs_snapshot(name = "web", region = region, disk_image = disk, tags = {"team": "web"})
    \\aws.image(name = "web", snapshot = snapshot, uefi_data = "uefi_line")
    \\
;
const snapshot = 0;
const image = 1;

/// The blocks of the disk that have data.
const data_blocks = [_]u32{ 0, 1, 5 };

/// A disk of 1 GiB.
const FakeDisks = struct {
    block: [castor.disk_block_bytes]u8 = undefined,
    reads: usize = 0,
    is_refused: bool = false,

    fn disk_source(disks: *FakeDisks) DiskSource {
        return .{ .context = disks, .shape = shape_of, .next_block = next_block, .refusal = refusal };
    }

    fn shape_of(_: *anyopaque, disk: *const castor.Disk) DiskSource.Shape {
        std.debug.assert(std.mem.eql(u8, disk.declaration.name, "web"));
        return .{ .size = 1 << 30, .data_blocks = data_blocks.len };
    }

    fn next_block(context: *anyopaque, _: *const castor.Disk, start: u32) DiskSource.Error!?DiskSource.Block {
        const disks: *FakeDisks = @ptrCast(@alignCast(context));
        disks.reads += 1;
        if (disks.is_refused) return error.DiskRefused;
        for (data_blocks) |index| {
            if (index < start) continue;
            @memset(&disks.block, @intCast(index + 1));
            return .{ .index = index, .bytes = &disks.block };
        }
        return null;
    }

    fn refusal(_: *anyopaque) []const u8 {
        return "castor cannot read its temporary file of the disk image web: the disk has a fault";
    }
};

const Fixture = struct {
    reader: Reader = .{},
    disks: FakeDisks = .{},
    run: *Run = undefined,

    fn start(fixture: *Fixture) !void {
        fixture.* = .{};
        fixture.run = try .start_with(source, .{ .file_reader = fixture.reader.file_reader() }, fixture.disks.disk_source());
    }

    fn service(fixture: *Fixture) *@FieldType(fake.Session, "service") {
        return &fixture.run.self.client.virginia.service;
    }

    /// How many requests wrote a block of the one snapshot.
    fn writes(fixture: *Fixture) usize {
        return fixture.service().blocks[0].writes;
    }

    /// Runs until castor has sent this many blocks.
    fn send(fixture: *Fixture, blocks: u32) !void {
        for (0..1000) |_| {
            if (fixture.run.apply.work_of(snapshot).upload) |upload| if (upload.sent == blocks) return;
            try testing.expect(fixture.run.poll());
        }
        return error.TestNoEnd;
    }

    fn expect_created(fixture: *Fixture, statuses: [2]Status) !void {
        try fixture.run.expect(&statuses);
        try testing.expectEqual(1, fixture.service().count(.snapshot));
        try testing.expectEqual(1, fixture.service().count(.image));
    }
};

test "castor sends the blocks with data, and makes the AMI from the complete snapshot" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    try run.finish();
    try fixture.expect_created(.{ .created, .created });
    const service = fixture.service();
    try testing.expectEqual(data_blocks.len, fixture.writes());
    try testing.expectEqual(1, service.blocks[0].size_gib);
    for (service.blocks[0].checksums, 0..) |checksum, index| {
        try testing.expectEqual(std.mem.findScalar(u32, &data_blocks, @intCast(index)) != null, checksum != null);
    }
    try testing.expectEqualStrings("web", service.resources[0].tag_value("team").?);
    for (service.resources[0..2]) |*resource| {
        try testing.expectEqualStrings("shop", resource.tag_value("castor:project").?);
        try testing.expectEqualStrings("web", resource.tag_value("castor:name").?);
        try testing.expect(resource.tag_value("castor:source") != null);
    }
    // The next run has nothing to send, so it needs no disk.
    fixture.disks.reads = 0;
    try run.restart();
    var memory: castor.DiskMemory = undefined;
    try testing.expectEqual(0, castor.find_needed_disks(&run.self.configuration.resources, &run.self.comparison, &memory).len);
    try run.expect(&.{ .same, .same });
    try testing.expectEqual(0, fixture.disks.reads);
}

test "the request for the AMI has what the firmware and the drivers need" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    // The body of the last request is that of `RegisterImage`.
    while (fixture.service().count(.image) == 0) try testing.expect(fixture.run.poll());
    const body = fixture.run.self.client.virginia.request.body;
    for ([_][]const u8{ "Action=RegisterImage&", "&Architecture=arm64&", "&RootDeviceName=%2Fdev%2Fxvda&", "&BlockDeviceMapping.1.Ebs.VolumeType=gp3&", "&BlockDeviceMapping.1.Ebs.DeleteOnTermination=true&", "&VirtualizationType=hvm&", "&BootMode=uefi&", "&EnaSupport=true", "&ImdsSupport=v2.0&", "&UefiData=QU1aTg%3D%3D&", "&TagSpecification.1.ResourceType=image&" }) |text| {
        errdefer std.debug.print("{s} is not in {s}\n", .{ text, body });
        try testing.expect(std.mem.find(u8, body, text) != null);
    }
}

test "castor finds out what AWS did when an answer gets lost" {
    for ([_][]const u8{ "StartSnapshot", "PutSnapshotBlock", "CompleteSnapshot", "RegisterImage" }) |action| {
        var fixture: Fixture = undefined;
        try fixture.start();
        defer fixture.run.end();
        fixture.run.client.lost_action = action;
        try fixture.run.finish();
        errdefer std.debug.print("{s}\n", .{action});
        try fixture.expect_created(.{ .created, .created });
        try testing.expectEqualStrings("", fixture.run.client.lost_action);
    }
}

test "the live part shows how much of the disk AWS has" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    try fixture.send(2);
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const resources = &run.self.configuration.resources;
    const view: castor.ProgressView = .{ .resources = resources, .apply = &run.apply, .layout = .init(resources, &run.apply), .canvas = .{ .terminal = .{ .writer = &writer, .mode = .no_color } }, .started_ms = 1_000 };
    try view.write_live(run.now_ms, 24);
    errdefer std.debug.print("{s}\n", .{writer.buffered()});
    // The disk has three blocks of 512 KiB with data.
    try testing.expect(std.mem.find(u8, writer.buffered(), "  sent 1 of 2 MiB\n") != null);
    try run.finish();
}

test "the next run sends the whole disk again after a stop" {
    for ([_]u32{ 0, 2 }) |sent| {
        var fixture: Fixture = undefined;
        try fixture.start();
        defer fixture.run.end();
        const run = fixture.run;
        if (sent > 0) try fixture.send(sent) else while (!run.apply.work_of(snapshot).is_created) try testing.expect(run.poll());
        run.apply.stop();
        try run.finish();
        try run.expect(&.{ .stopped, .not_created });
        try testing.expectEqual(sent, fixture.writes());
        try testing.expectEqualStrings("The snapshot has only a part of the disk, or none of it. The next castor apply sends all of it again", castor.apply_note_of(&run.apply, snapshot).?);
        try run.restart();
        var memory: castor.DiskMemory = undefined;
        try testing.expectEqual(1, castor.find_needed_disks(&run.self.configuration.resources, &run.self.comparison, &memory).len);
        try run.finish();
        try fixture.expect_created(.{ .ready, .created });
        try testing.expectEqual(sent + data_blocks.len, fixture.writes());
    }
}

test "castor waits for a snapshot whose end an earlier run sent" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    try fixture.send(2);
    run.apply.stop();
    try run.finish();
    try run.restart();
    // The fake refuses each block from here on, as AWS does after the end.
    try fake.set_snapshot_state(&fixture.service().resources[0], "completed");
    try run.finish();
    try fixture.expect_created(.{ .ready, .created });
    try testing.expectEqual(2, fixture.writes());
}

test "the next run waits while AWS still completes the snapshot of an earlier run" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    try fixture.send(1);
    fixture.service().blocks[0].is_slow = true;
    while (run.apply.work_of(snapshot).step == .upload) try testing.expect(run.poll());
    run.apply.stop();
    try run.finish();
    try run.expect(&.{ .stopped, .not_created });
    try run.restart();
    const started_ms = run.now_ms;
    while (run.now_ms < started_ms + 600_000) try testing.expect(run.poll());
    try fake.set_snapshot_state(&fixture.service().resources[0], "completed");
    try run.finish();
    try fixture.expect_created(.{ .ready, .created });
    try testing.expectEqual(data_blocks.len, fixture.writes());
}

test "the dry run says that a snapshot is not complete" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    try fixture.send(1);
    run.apply.stop();
    try run.finish();
    try run.restart();
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    const self = run.self;
    try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &writer, .mode = .no_color }, .{});
    try testing.expect(std.mem.find(u8, writer.buffered(), "1 resource is not ready yet. castor apply finishes this\n") != null);
    writer.end = 0;
    try (castor.JsonShow{ .writer = &writer, .folder_path = "" }).show_comparison(&self.configuration, &self.comparison, .{});
    try testing.expect(std.mem.find(u8, writer.buffered(), ",\"unfinished\":1,") != null);
}

test "castor waits after a lost answer while AWS still completes the snapshot" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    try fixture.send(data_blocks.len);
    fixture.service().blocks[0].is_slow = true;
    run.client.lost_action = "CompleteSnapshot";
    const started_ms = run.now_ms;
    while (run.now_ms < started_ms + 600_000) try testing.expect(run.poll());
    try testing.expectEqualStrings("", run.client.lost_action);
    try fake.set_snapshot_state(&fixture.service().resources[0], "completed");
    try run.finish();
    try fixture.expect_created(.{ .created, .created });
}

test "castor knows that a snapshot is not complete when a block of the first run fails" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    try fixture.send(1);
    run.client.refused_action = "PutSnapshotBlock";
    run.client.is_throttled = true;
    try testing.expect(run.poll());
    run.apply.stop();
    try run.finish();
    try testing.expectStringStartsWith(castor.apply_note_of(&run.apply, snapshot).?, "The snapshot has only a part of the disk");
}

test "a pending snapshot that AWS gave up fails, and the next run makes a new one" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    try fixture.send(2);
    run.apply.stop();
    try run.finish();
    try run.restart();
    try fake.set_snapshot_state(&fixture.service().resources[0], "error");
    try run.finish();
    try run.expect(&.{ .failed, .skipped });
    try testing.expectEqualStrings("The next castor apply creates a new one", castor.apply_note_of(&run.apply, snapshot).?);
    try run.restart();
    try run.finish();
    try run.expect(&.{ .created, .created });
    try testing.expectEqual(2, fixture.service().count(.snapshot));
}

test "a block that AWS refuses ends the snapshot, and the AMI is not created" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    run.client.refused_action = "PutSnapshotBlock";
    run.client.refused_code = "ValidationException";
    try run.finish();
    try run.expect(&.{ .failed, .skipped });
    try testing.expectEqualStrings("ValidationException", run.apply.work_of(snapshot).failure.?.code);
    try testing.expectEqual(0, fixture.writes());
}

test "AWS refuses the end of a snapshot that stays pending" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    run.client.refused_action = "CompleteSnapshot";
    run.client.refused_code = "ValidationException";
    try run.finish();
    try run.expect(&.{ .failed, .skipped });
    try testing.expectEqualStrings("the account has too many", run.apply.work_of(snapshot).failure.?.message);
    try testing.expect(run.now_ms >= 901_000 and run.now_ms < 1_020_000);
    try testing.expectEqualStrings("castor does not know whether AWS has the whole disk. The next castor apply finds out", castor.apply_note_of(&run.apply, snapshot).?);
}

test "castor sends the block again after AWS got too many requests" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    try fixture.send(1);
    run.client.refused_action = "PutSnapshotBlock";
    run.client.is_throttled = true;
    try testing.expect(run.poll());
    try testing.expect(run.apply.work_of(snapshot).is_throttled);
    run.client.refused_action = "";
    try run.finish();
    try fixture.expect_created(.{ .created, .created });
    try testing.expectEqual(data_blocks.len, fixture.writes());
}

test "a disk that castor cannot read again makes no AMI" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    fixture.disks.is_refused = true;
    try fixture.run.finish();
    try fixture.run.expect(&.{ .failed, .skipped });
    try testing.expectEqualStrings("castor cannot read its temporary file of the disk image web: the disk has a fault", fixture.run.apply.work_of(snapshot).failure.?.message);
    try testing.expectEqual(1, fixture.service().count(.snapshot));
    try testing.expectEqual(0, fixture.writes());
}

test "castor does not register an AMI with other keys than those that it checked" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    fixture.reader.has_other_uefi_data = true;
    try fixture.run.finish();
    try fixture.run.expect(&.{ .created, .failed });
    try testing.expectStringStartsWith(fixture.run.apply.work_of(image).failure.?.message, "the file of uefi_data changed while castor ran");
    try testing.expectEqual(0, fixture.service().count(.image));
}

test "the state of a project remembers a snapshot whose start got no answer" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.run.end();
    const run = fixture.run;
    var state: State = .{};
    run.state = &state;
    try run.restart();
    run.client.lost_action = "StartSnapshot";
    while (run.apply.work_of(snapshot).lost_answer == null) try testing.expect(run.poll());
    // A crash.
    try run.restart();
    try testing.expect(run.apply.work_of(snapshot).was_there or run.apply.work_of(snapshot).earlier_create_s != null);
    try run.finish();
    try testing.expectEqual(1, fixture.service().count(.snapshot));
    try testing.expectEqual(1, fixture.service().count(.image));
}
