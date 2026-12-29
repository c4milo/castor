//! Fakes of AWS services for tests, in memory. They do no I/O: a test gives them the request, and gets the response.
pub const Ec2 = @import("ec2.zig").Ec2;
pub const Request = @import("ec2.zig").Request;
pub const Response = @import("ec2.zig").Response;

test {
    _ = @import("ec2.zig");
    _ = @import("form.zig");
    _ = @import("resource.zig");
}
