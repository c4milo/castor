//! The way of logs and metrics out of CoreWeave: `coreweave.observability_telemetry_relay_endpoint_https`,
//! `coreweave.observability_telemetry_relay_endpoint_s3` and `coreweave.observability_telemetry_relay_pipeline`.
//!
//! No argument takes the credentials of an endpoint, because each person who can read the files could read them too.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("../checks.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const rules_module = @import("rules.zig");
const scope_module = @import("../scope.zig");
const AvailabilityZone = @import("zone.zig").AvailabilityZone;

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const text_module = dique.text;

const display_name_rule: Rule = .{ .text = .{ .characters_max = limits.telemetry_display_name_characters_max } };
const slug_rule = rules_module.slug(limits.telemetry_slug_characters_max);

pub const TelemetryRelayCompression = enum { COMPRESSION_TYPE_NONE, COMPRESSION_TYPE_GZIP };

pub const TelemetryRelayTls = struct {
    /// The certificate of the authority that signs that of the endpoint, in base 64.
    certificate_authority_data: []const u8,

    pub const rules = .{ .certificate_authority_data = rules_module.base64 };
};

/// A server that takes telemetry over HTTPS.
pub const ObservabilityTelemetryRelayEndpointHttps = struct {
    slug: []const u8,
    display_name: []const u8,
    endpoint: []const u8,
    compression: ?TelemetryRelayCompression = null,
    tls: ?TelemetryRelayTls = null,

    pub const rules = .{
        .slug = slug_rule,
        .display_name = display_name_rule,
        .endpoint = Rule{ .format = .{ .is_valid = is_https_url, .description = std.fmt.comptimePrint("a URL such as https://logs.example.com/ingest, with {d} characters or fewer", .{limits.telemetry_url_characters_max}) } },
    };

    pub const key: Key = .{ .fields = &.{"slug"} };
    pub const name_field = "slug";

    pub fn check(endpoint: ObservabilityTelemetryRelayEndpointHttps, scope: Scope) Error!void {
        try refuse_slug_of(scope, ObservabilityTelemetryRelayEndpointS3, endpoint.slug);
        const tls = endpoint.tls orelse return;
        try dique.check_text(scope.at(.{ .list = "tls" }), "certificate_authority_data", tls.certificate_authority_data, limits.telemetry_certificate_characters_max);
    }
};

/// A bucket of S3, or of a store with the same API, that takes telemetry.
pub const ObservabilityTelemetryRelayEndpointS3 = struct {
    slug: []const u8,
    display_name: []const u8,
    /// Such as `s3://logs/coreweave/`.
    uri: []const u8,
    region: []const u8,

    pub const rules = .{
        .slug = slug_rule,
        .display_name = display_name_rule,
        .uri = Rule{ .format = .{ .is_valid = is_s3_uri, .description = std.fmt.comptimePrint("the URI of a bucket such as s3://logs/coreweave/, with {d} characters or fewer", .{limits.telemetry_url_characters_max}) } },
        .region = Rule{ .text = .{ .characters_max = limits.telemetry_region_characters_max } },
    };

    pub const key: Key = .{ .fields = &.{"slug"} };
    pub const name_field = "slug";

    pub fn check(endpoint: ObservabilityTelemetryRelayEndpointS3, scope: Scope) Error!void {
        try refuse_slug_of(scope, ObservabilityTelemetryRelayEndpointHttps, endpoint.slug);
    }
};

/// The endpoints of both types share their slugs.
fn refuse_slug_of(scope: Scope, comptime Other: type, slug: []const u8) Error!void {
    var others = scope.resources.all(Other);
    while (others.next()) |other| {
        if (std.mem.eql(u8, other.slug, slug)) return scope.refuse("slug", "an endpoint of the other type has \"{s}\" already", .{slug});
    }
}

/// Sends one stream of telemetry to an endpoint.
pub const ObservabilityTelemetryRelayPipeline = struct {
    slug: []const u8,
    /// The stream of CoreWeave, such as `logs-customer-cluster`.
    source_slug: []const u8,
    endpoint_https: ?Handle(ObservabilityTelemetryRelayEndpointHttps) = null,
    endpoint_s3: ?Handle(ObservabilityTelemetryRelayEndpointS3) = null,
    /// An empty list is every zone with a cluster of the organization.
    zones: []const AvailabilityZone = &.{},

    pub const rules = .{
        .slug = rules_module.slug(limits.telemetry_pipeline_slug_characters_max),
        .source_slug = slug_rule,
    };

    pub const key: Key = .{ .fields = &.{"slug"} };
    pub const name_field = "slug";

    pub fn check(pipeline: ObservabilityTelemetryRelayPipeline, scope: Scope) Error!void {
        try checks.check_exactly_one(scope, pipeline, &.{ "endpoint_https", "endpoint_s3" });
        try checks.refuse_repeated(scope, "zones", pipeline.zones);
    }
};

fn is_https_url(text: []const u8) bool {
    return text.len <= limits.telemetry_url_characters_max and std.mem.startsWith(u8, text, "https://") and rules_module.is_url(text);
}

/// Whether the text is `s3://`, the name of a bucket, and an optional path.
fn is_s3_uri(text: []const u8) bool {
    if (text.len > limits.telemetry_url_characters_max or text_module.count_characters(text) == null) return false;
    const rest = std.mem.cutPrefix(u8, text, "s3://") orelse return false;
    const bucket = rest[0 .. std.mem.findScalar(u8, rest, '/') orelse rest.len];
    return bucket.len > 1 and rules_module.has_alphanumeric_ends(bucket) and text_module.has_only(bucket, text_module.is_lower_or_digit, ".-");
}

test "the addresses of the endpoints" {
    for ([_][]const u8{ "https://logs.example.com", "https://logs.example.com:8443/ingest?a=b" }) |text| try std.testing.expect(is_https_url(text));
    for ([_][]const u8{ "", "http://logs.example.com", "https://", "logs.example.com", "https://" ++ "a" ** 2041 }) |text| try std.testing.expect(!is_https_url(text));
    for ([_][]const u8{ "s3://logs", "s3://logs/", "s3://a.b-c/d e" }) |text| try std.testing.expect(is_s3_uri(text));
    for ([_][]const u8{ "", "logs", "s3://", "s3://a", "s3:///a", "s3://Logs", "s3://-logs", "s3://logs-/a", "s3://logs/a\n", "s3://logs/" ++ "a" ** 2039 }) |text| try std.testing.expect(!is_s3_uri(text));
}
