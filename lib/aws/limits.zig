//! The limits of the library.
const std = @import("std");
const xml = @import("stdx").encoding.xml;

/// The digits of the longest number in a request, and its sign.
pub const digits_max: usize = std.fmt.count("{d}", .{std.math.minInt(i64)});
/// The bytes of a region's name, such as `us-east-1`.
pub const region_bytes_max: usize = 64;
/// The bytes of a service's name in a host, such as `elasticloadbalancing`.
pub const endpoint_prefix_bytes_max: usize = 32;
/// The bytes of a host's name.
pub const host_bytes_max: usize = endpoint_prefix_bytes_max + ".".len + region_bytes_max + ".amazonaws.com.cn".len;
/// What the XML of an answer may have. AWS's own answers use no attribute but `xmlns`, and no document type.
pub const response_xml: xml.Limits = .{
    .token_len = 0,
    .depth = 32,
    .attributes = 8,
    .namespaces = 8,
    .names_len = 1024,
    .decoded_text_len = 1024,
    .declarations = 0,
    .declarations_len = 0,
};
