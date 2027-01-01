//! The identity providers that an account trusts: `aws.iam_oidc_provider` and `aws.iam_saml_provider`. A role names one in
//! its trust policy, so that a program or a person outside AWS can assume the role without a long-lived key.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const dique = @import("dique");
const domain_name = @import("../domain_name.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const text_module = dique.text;

const url_scheme = "https://";

/// AWS::IAM::OIDCProvider
pub const IamOidcProvider = struct {
    /// Becomes a tag, because AWS knows the provider only by its URL.
    name: []const u8,
    account: Handle(location.Account),
    /// What the tokens of the provider have as `iss`, such as `https://token.actions.githubusercontent.com`.
    url: []const u8,
    /// What the tokens can have as `aud`, such as `sts.amazonaws.com`.
    client_id_list: []const []const u8 = &.{},
    /// The SHA-1 hashes of certificates of the provider. Without them, AWS gets one itself.
    thumbprint_list: []const []const u8 = &.{},
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        .url = Rule{ .format = .{ .is_valid = is_provider_url, .description = std.fmt.comptimePrint("an https URL without a port or a query, of {d} characters or fewer", .{limits.oidc_provider_url_characters_max}) } },
        .client_id_list = Rule{ .text = .{ .characters_max = limits.oidc_client_id_characters_max } },
        .thumbprint_list = Rule{ .format = .{ .is_valid = is_thumbprint, .description = std.fmt.comptimePrint("a SHA-1 hash of {d} hexadecimal digits", .{limits.oidc_thumbprint_characters}) } },
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(provider: IamOidcProvider, scope: Scope) Error!void {
        if (std.ascii.startsWithIgnoreCase(provider.name, "aws:")) return scope.refuse("name", "\"{s}\" starts with aws:, which AWS keeps for itself", .{provider.name});
        try checks.check_iam_tag_values(scope, provider.tags);
        try dique.check_count(scope, "client_id_list", provider.client_id_list.len, limits.oidc_client_ids_max);
        try dique.check_count(scope, "thumbprint_list", provider.thumbprint_list.len, limits.oidc_thumbprints_max);
        try scope.check_unique("client_id_list", provider.client_id_list);
        try scope.check_unique("thumbprint_list", provider.thumbprint_list);
        var others = scope.resources.all(IamOidcProvider);
        while (others.next()) |other| {
            if (other.account.index != provider.account.index or !std.ascii.eqlIgnoreCase(other.url, provider.url)) continue;
            return scope.refuse("url", "{s} has this URL already, and an account can have it only once", .{other.name});
        }
    }

    /// The URL without `https://`, as the ARN of the provider and the keys of its conditions have it.
    pub fn issuer(provider: IamOidcProvider) []const u8 {
        return provider.url[url_scheme.len..];
    }
};

/// AWS::IAM::SAMLProvider
pub const IamSamlProvider = struct {
    name: []const u8,
    account: Handle(location.Account),
    /// The XML that the provider gives, with its certificates. It has no secret.
    saml_metadata_document: []const u8,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.saml_provider_name_characters_max, .other_characters = "._-" } },
        // The document has more than one line, and the text rule allows no line feed.
        .saml_metadata_document = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(provider: IamSamlProvider, scope: Scope) Error!void {
        try checks.check_iam_tag_values(scope, provider.tags);
        const range = limits.saml_metadata_document_characters;
        const characters = std.unicode.utf8CountCodepoints(provider.saml_metadata_document) catch return scope.refuse("saml_metadata_document", "the text is not UTF-8", .{});
        if (characters < range.min or characters > range.max) return scope.refuse("saml_metadata_document", "the text has {d} characters, which is not between {d} and {d}", .{ characters, range.min, range.max });
    }
};

fn is_provider_url(text: []const u8) bool {
    if (text.len > limits.oidc_provider_url_characters_max) return false;
    const rest = std.mem.cutPrefix(u8, text, url_scheme) orelse return false;
    const host, const path = std.mem.cutScalar(u8, rest, '/') orelse .{ rest, "" };
    return domain_name.is_domain_name(host) and text_module.has_only(path, std.ascii.isAlphanumeric, "/-._~%");
}

fn is_thumbprint(text: []const u8) bool {
    return text.len == limits.oidc_thumbprint_characters and text_module.has_only(text, std.ascii.isHex, "");
}

test "the URLs of OIDC providers" {
    const longest = "https://a.example.com/" ++ "a" ** (255 - "https://a.example.com/".len);
    for ([_][]const u8{ "https://token.actions.githubusercontent.com", "https://oidc.eks.us-east-1.amazonaws.com/id/ABC", longest }) |text| try std.testing.expect(is_provider_url(text));
    for ([_][]const u8{ "", "https://", "http://example.com", "example.com", "https://example.com:443", "https://example.com?a=b", "https://example.com/a?b", "https://example.com/#a", "https://user@example.com", "https://example.com/a b", longest ++ "a" }) |text| try std.testing.expect(!is_provider_url(text));
}
