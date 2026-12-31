//! The names of hosts and of domains (RFC 1035, section 2.3).
const std = @import("std");
const dique = @import("dique");
const limits = @import("../limits.zig");

const text_module = dique.text;

/// Whether the text is a domain name without the dot of the root at its end. `_` is right too, as in `_acme-challenge`.
pub fn is_domain_name(name: []const u8) bool {
    if (name.len > limits.domain_name_characters_max) return false;
    var labels = std.mem.splitScalar(u8, name, '.');
    while (labels.next()) |label| {
        if (label.len == 0 or label.len > limits.domain_label_characters_max) return false;
        if (label[0] == '-' or label[label.len - 1] == '-') return false;
        if (!text_module.has_only(label, std.ascii.isAlphanumeric, "-_")) return false;
    }
    return true;
}

test "domain names" {
    for ([_][]const u8{ "example.com", "Example.com", "a.b-c.example.com", "_acme-challenge.example.com", "a" ** 63 ++ ".com" }) |name| try std.testing.expect(is_domain_name(name));
    for ([_][]const u8{ "", ".", "example.com.", "a..com", "-a.com", "a-.com", "a b.com", "*.com", "a" ** 64 ++ ".com" }) |name| try std.testing.expect(!is_domain_name(name));
}
