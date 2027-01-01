//! The resources of Redfish that a file can declare: a BMC, a host that it controls, and an ISO image that the host can boot
//! from. Each one is a Zig struct, whose fields are the named arguments of a function in Starlark. The function has the
//! name of its field in `Resource`.
//!
//! The names are those of the schemas of DMTF, https://redfish.dmtf.org/schemas/v1/, in lower case with underscores.
//! A resource takes the resource that it belongs to. These names differ:
//!
//! - Service: Redfish calls it the service root. The names of its arguments are castor's own.
//! - The type of a service is `RedfishService`, because `Service` alone says too little in an annotation.
//! - Computer system: `name` is castor's own, because a BMC often gives each host the same `Name`.
const alondra = @import("alondra");
const computer_system = @import("computer_system.zig");
const resource = @import("../resource.zig");
const resource_list = @import("../resource_list.zig");
const service = @import("service.zig");
const virtual_media = @import("virtual_media.zig");

/// One declared resource of Redfish. The name of the field is the name of the function.
pub const Resource = union(enum) {
    redfish_service: service.RedfishService,
    redfish_computer_system: computer_system.ComputerSystem,
    redfish_virtual_media: virtual_media.VirtualMedia,
};

/// Gives the files every function and type of Redfish. The functions add to `resources`, which must not move.
pub fn define(evaluator: *alondra.Evaluator, resources: *resource_list.ResourceList) alondra.Error!void {
    try resource.define(evaluator, resources, Resource, null);
}
