//! `aws_secrets_manager_secret`. A file never has the value in it, because everyone who can read the file could
//! read the value too. It can name an encrypted value of another file.
const alondra = @import("alondra");
const dique = @import("dique");
const kms_key = @import("kms_key.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const Secret = @import("../../builtin/encrypted_secret.zig").Secret;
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
    /// Null means that castor does not set the value.
    secret_string: ?alondra.Handle(Secret) = null,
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
