//! Fakes of AWS services for tests, in memory. They do no I/O: a test gives them the request, and gets the response.
pub const Ec2 = @import("ec2.zig").Ec2;
pub const Request = @import("ec2.zig").Request;
pub const Response = @import("ec2.zig").Response;
pub const Resource = @import("resource.zig").Resource;
pub const ResourceType = @import("resource.zig").ResourceType;
pub const Route = @import("ec2_routes.zig").Route;
pub const SecurityGroupRule = @import("ec2_security_groups.zig").Rule;
pub const set_snapshot_state = @import("ebs.zig").set_state;
pub const Session = @import("session.zig").Session;

test {
    // stdx's C code links only together with its Zig part. `Session` uses that part, but no test of this module does.
    _ = &@import("stdx").crypto.init;
    _ = @import("ec2.zig");
    _ = @import("ec2_connections.zig");
    _ = @import("ec2_instances.zig");
    _ = @import("ec2_routes.zig");
    _ = @import("ec2_security_groups.zig");
    _ = @import("ec2_volumes.zig");
    _ = @import("form.zig");
    _ = @import("resource.zig");
    _ = @import("session.zig");
}
