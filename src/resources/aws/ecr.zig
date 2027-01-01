//! Amazon ECR, the registry of AWS for container images: `aws.ecr_repository` and `aws.ecr_image`.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const has_pem_text = @import("../../secret_names.zig").has_pem_text;
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const oci = @import("oci");
const oci_image = @import("../../oci_image.zig");
const pem_name_reason = @import("../../system_checks.zig").pem_name_reason;
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

const name_rule = std.fmt.comptimePrint("\"{{s}}\" is not a valid repository name. Write {d} to {d} characters: lowercase letters and digits, with \".\", \"_\", \"__\", hyphens or \"/\" between them, such as shop/web", .{ limits.ecr_repository_name_characters_min, limits.ecr_repository_name_characters_max });

/// AWS::ECR::Repository
pub const EcrRepository = struct {
    name: []const u8,
    region: Handle(location.Region),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{ .name = Rule.custom };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(repository: EcrRepository, scope: Scope) Error!void {
        // The next message shows the name.
        if (has_pem_text(repository.name)) return scope.refuse("name", pem_name_reason, .{});
        if (!is_repository_name(repository.name)) return scope.refuse("name", name_rule, .{repository.name});
    }
};

/// An `Image` in the API of ECR: an OCI image of the files in a repository. It has no AWS tags, because ECR gives an image none.
pub const EcrImage = struct {
    repository: Handle(EcrRepository),
    oci_image: oci_image.OciImage,

    pub const rules = .{ .oci_image = Rule.custom };

    pub const key: Key = .{ .fields = &.{ "repository", "oci_image" } };
    pub const parent = "repository";

    pub fn check(image: EcrImage, scope: Scope) Error!void {
        if (scope.resources.disks.images.find(image.oci_image) == null) return scope.refuse("oci_image", "it is not the result of a call of oci_image", .{});
        try image.refuse_same_digest(scope);
    }

    /// Two images with the same files are one image at ECR. The list refuses the same image twice.
    fn refuse_same_digest(image: EcrImage, scope: Scope) Error!void {
        const name = image.oci_image.name;
        for (scope.resources.entries.items) |*entry| {
            const other = entry.as(EcrImage) orelse continue;
            if (other.repository.index != image.repository.index or !std.mem.eql(u8, other.oci_image.digest, image.oci_image.digest)) continue;
            if (std.mem.eql(u8, other.oci_image.name, name)) continue;
            const earlier = entry.trace.call(0).position;
            scope.mistake.help.print("Remove one of the two calls", .{});
            return scope.refuse("oci_image", "{s} has the same digest as {s}, which {s}:{d}:{d} puts in this repository", .{ name, other.oci_image.name, earlier.file, earlier.line, earlier.column });
        }
    }
};

/// The pattern of `RepositoryName` in CloudFormation: the names of OCI, with slashes between them.
fn is_repository_name(text: []const u8) bool {
    if (text.len < limits.ecr_repository_name_characters_min or text.len > limits.ecr_repository_name_characters_max) return false;
    var parts = std.mem.splitScalar(u8, text, '/');
    while (parts.next()) |part| {
        if (!oci.is_repository_name(part)) return false;
    }
    return true;
}

test "the names of repositories" {
    for ([_][]const u8{ "ab", "web", "shop/web", "a.b_c-d/e1", "a__b", "a--b", "1a", "a" ** 256 }) |name| try std.testing.expect(is_repository_name(name));
    for ([_][]const u8{ "", "a", "Web", "/web", "web/", "a//b", "a-/b", "a..b", "a_-b", "a b", "a:b", "a" ** 257 }) |name| try std.testing.expect(!is_repository_name(name));
}
