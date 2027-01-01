//! A client of Redfish, https://redfish.dmtf.org, for the virtual CD drive, the boot and the power of a host. It writes the
//! requests and reads the answers, and the program that uses it sends them. It does no I/O, and knows nothing about castor.
//!
//! The rules come from the schemas of DMTF. For what products do differently, they come from the documents of the vendors and
//! from sushy, https://opendev.org/openstack/sushy.
pub const message = @import("message.zig");
pub const schema = @import("schema.zig");
pub const session = @import("session.zig");
pub const Session = session.Session;

comptime {
    // colibri's C code links only together with its Zig part, and a program with this module can use neither. This line names
    // a function that uses that part.
    _ = &@import("colibri").sigv4.Request.sign;
}

test {
    _ = message;
    _ = schema;
    _ = session;
}
