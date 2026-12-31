//! `aws_secrets_manager_secret`. A file declares the secret and never its value, because everyone who can read the file
//! could read the value too.
const alondra = @import("alondra");
const dique = @import("dique");
const kms_key = @import("kms_key.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const scope_module = @import("../scope.zig");

const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// AWS::SecretsManager::Secret
pub const SecretsManagerSecret = struct {
    name: []const u8,
    region: alondra.Handle(location.Region),
    description: ?[]const u8 = null,
    /// Null means AWS's own key for the account, `aws/secretsmanager`. Another account cannot use that key.
    kms_key_id: ?[]const u8 = null,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.secret_name_characters_max, .other_characters = "/_+=.@-" } },
        .description = Rule{ .text = .{ .characters_max = limits.secret_description_characters_max } },
        .kms_key_id = kms_key.rule,
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(secret: SecretsManagerSecret, scope: Scope) alondra.Error!void {
        try kms_key.check_region(scope, secret, "kms_key_id", secret.kms_key_id);
    }
};
