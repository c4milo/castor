//! The message for each mistake in CoreWeave Inference and the telemetry relay, and what is right at the edge of a rule.
const std = @import("std");
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const claim_message = "coreweave.inference_capacity_claim: for parameter ";
const gateway_message = "coreweave.inference_gateway: for parameter ";
const deployment_message = "coreweave.inference_deployment: for parameter ";
const load_message = "coreweave.inference_hot_load: for parameter ";
const https_message = "coreweave.observability_telemetry_relay_endpoint_https: for parameter ";
const s3_message = "coreweave.observability_telemetry_relay_endpoint_s3: for parameter ";
const pipeline_message = "coreweave.observability_telemetry_relay_pipeline: for parameter ";

const not_text = " is not a text with one or more characters, and none of them a control character";
const not_label = " is not a name with 1 to 63 letters, digits and hyphens, and a letter or a digit at each end";
const not_block = " is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/48";
const networks = "['10.0.' + str(i) + '.0/24' for i in range(";

/// The same call, without the name for its value. A file cannot give a name twice.
inline fn unnamed(comptime call: []const u8) []const u8 {
    return comptime call[std.mem.find(u8, call, " = ").? + 3 ..];
}

inline fn claim(comptime name: []const u8, comptime count: []const u8, comptime zones: []const u8) []const u8 {
    return "coreweave.inference_capacity_claim(name = " ++ name ++ ", resources = InferenceCapacityClaimResources(instance_type = 'gb200-4x', instance_count = " ++ count ++ ", capacity_type = 'CAPACITY_TYPE_MANAGED', zones = " ++ zones ++ "))";
}

const auth = "auth = InferenceGatewayAuth(coreweave = InferenceCoreweaveAuth()), ";
const routing = "routing = InferenceGatewayRouting(path_based = InferencePathBasedRouting()), ";
const zones_argument = "zones = ['US-EAST-04A'], ";

inline fn gateway(comptime arguments: []const u8) []const u8 {
    return "gateway_x = coreweave.inference_gateway(" ++ arguments ++ ")\n";
}

inline fn endpoint(comptime arguments: []const u8) []const u8 {
    return gateway("name = 'x', " ++ zones_argument ++ auth ++ routing ++ "endpoint_configuration = InferenceEndpointConfiguration(" ++ arguments ++ ")");
}

/// The lines before a deployment.
const parts = "files = coreweave.object_storage_bucket(name = 'files', zone = 'US-EAST-04A')\n" ++
    gateway("name = 'x', " ++ zones_argument ++ auth ++ routing) ++
    "claims = [" ++ claim("'c' + str(i)", "1", "['US-EAST-04A']") ++ " for i in range(13)]\n";

const runtime = "runtime = InferenceRuntime(engine = 'vllm'), ";
const resources = "resources = InferenceResources(instance_type = 'gb200-4x', gpu_count = 4), ";
const model = "model = InferenceModel(name = 'llama', bucket = files, path = 'llama'), ";
const autoscaling = "autoscaling = InferenceAutoscaling(min = 1, max = 1), ";

inline fn deployment(comptime arguments: []const u8) []const u8 {
    return parts ++ "served = coreweave.inference_deployment(name = 'x', gateways = [gateway_x], " ++ arguments ++ ")\n";
}

inline fn good_deployment(comptime arguments: []const u8) []const u8 {
    return deployment(runtime ++ resources ++ model ++ autoscaling ++ arguments);
}

inline fn scaled(comptime arguments: []const u8) []const u8 {
    return deployment(runtime ++ resources ++ model ++ "autoscaling = InferenceAutoscaling(" ++ arguments ++ ")");
}

/// A deployment with the prefill apart.
inline fn prefill(comptime gpu_count: []const u8, comptime scaling: []const u8) []const u8 {
    return deployment("runtime = InferenceRuntime(engine = 'dynamo-vllm'), " ++ resources ++ model ++ autoscaling ++
        "pd = InferencePrefillDecode(prefill_resources = InferenceResources(instance_type = 'a', gpu_count = " ++ gpu_count ++ "), prefill_autoscaling = InferencePrefillAutoscaling(" ++ scaling ++ "))");
}

const hot_load = "hot_load = InferenceHotLoadSource(bucket = files, transition_mode = 'TRANSITION_MODE_ASYNC'";

inline fn load(comptime arguments: []const u8) []const u8 {
    return good_deployment(hot_load ++ ")") ++ "coreweave.inference_hot_load(deployment = served, " ++ arguments ++ ")";
}

const metadata = "incremental_snapshot_metadata = InferenceIncrementalSnapshotMetadata(previous_snapshot_identity = 'v0', compression_format = 'COMPRESSION_FORMAT_ZSTD', checksum_format = 'CHECKSUM_FORMAT_ADLER32')";

inline fn https_endpoint(comptime arguments: []const u8) []const u8 {
    return "https = coreweave.observability_telemetry_relay_endpoint_https(" ++ arguments ++ ")\n";
}

inline fn s3_endpoint(comptime arguments: []const u8) []const u8 {
    return "s3 = coreweave.observability_telemetry_relay_endpoint_s3(" ++ arguments ++ ")\n";
}

const good_https_endpoint = https_endpoint("slug = 'logs', display_name = 'Logs', endpoint = 'https://logs.example.com'");
const good_s3_endpoint = s3_endpoint("slug = 'archive', display_name = 'Archive', uri = 's3://logs', region = 'us-east-1'");

inline fn pipeline(comptime arguments: []const u8) []const u8 {
    return good_https_endpoint ++ good_s3_endpoint ++ "coreweave.observability_telemetry_relay_pipeline(source_slug = 'logs-customer-cluster', " ++ arguments ++ ")";
}

test "a capacity claim" {
    try expect_failures(&.{
        .{ claim("'-x'", "1", "['US-EAST-04A']"), claim_message ++ "name: \"-x\"" ++ not_label },
        .{ claim("'x'", "0", "['US-EAST-04A']"), claim_message ++ "resources.instance_count: 0 is not between 1 and 4294967295" },
        .{ claim("'x'", "1", "[]"), claim_message ++ "resources.zones: a claim has exactly one zone, and not 0" },
        .{ claim("'x'", "1", "['US-EAST-04A', 'US-EAST-04B']"), claim_message ++ "resources.zones: a claim has exactly one zone, and not 2" },
        .{ claim("'x'", "1", "['US-EAST-04A']") ++ "\n" ++ claim("'x'", "1", "['US-EAST-04B']"), "coreweave.inference_capacity_claim: a.star:22:35 already declares one with the same name" },
    });
    try expect_success(claim("'" ++ "a" ** 63 ++ "'", "1", "['US-EAST-04A']"));
}

test "an inference gateway" {
    try expect_failures(&.{
        .{ gateway("name = 'a.b', " ++ zones_argument ++ auth ++ routing), gateway_message ++ "name: \"a.b\"" ++ not_label },
        .{ gateway("name = '" ++ "a" ** 39 ++ "', " ++ zones_argument ++ auth ++ routing), gateway_message ++ "name: the text has 39 characters, and the limit is 38" },
        .{ gateway("name = 'x', zones = [], " ++ auth ++ routing), gateway_message ++ "zones: the gateway needs a zone" },
        .{ gateway("name = 'x', zones = ['US-EAST-04A', 'US-EAST-04A'], " ++ auth ++ routing), gateway_message ++ "zones: the list has US-EAST-04A twice" },
        .{ gateway("name = 'x', auth = InferenceGatewayAuth(), " ++ zones_argument ++ routing), gateway_message ++ "auth: it needs exactly one of coreweave or weights_and_biases" },
        .{ gateway("name = 'x', auth = InferenceGatewayAuth(coreweave = InferenceCoreweaveAuth(), weights_and_biases = InferenceWeightsAndBiasesAuth()), " ++ zones_argument ++ routing), gateway_message ++ "auth: it needs exactly one of coreweave or weights_and_biases" },
        .{ gateway("name = 'x', routing = InferenceGatewayRouting(), " ++ zones_argument ++ auth), gateway_message ++ "routing: it needs exactly one of body_based, header_based or path_based" },
        .{ gateway("name = 'x', routing = InferenceGatewayRouting(header_based = InferenceHeaderBasedRouting(header_name = '" ++ "a" ** 101 ++ "')), " ++ zones_argument ++ auth), gateway_message ++ "routing.header_based.header_name: the text has 101 characters, and the limit is 100" },
        .{ gateway("name = 'x', " ++ zones_argument ++ auth ++ routing) ++ unnamed(gateway("name = 'x', " ++ zones_argument ++ auth ++ routing)), "coreweave.inference_gateway: a.star:22:40 already declares one with the same name" },
        .{ endpoint("additional_dns = ['models.example.com.']"), gateway_message ++ "endpoint_configuration.additional_dns: \"models.example.com.\" is not a domain name such as models.example.com, without a dot at its end" },
        .{ endpoint("additional_dns = ['a.example', 'a.example']"), gateway_message ++ "endpoint_configuration.additional_dns: the list has a.example twice" },
        .{ endpoint("allowed_source_ip_ranges = ['10.0.0.1']"), gateway_message ++ "endpoint_configuration.allowed_source_ip_ranges: \"10.0.0.1\"" ++ not_block },
        .{ endpoint("allowed_source_ip_ranges = " ++ networks ++ "51)]"), gateway_message ++ "endpoint_configuration.allowed_source_ip_ranges: 51 networks are more than 50" },
    });
    try expect_success(endpoint("additional_dns = ['a.example'], allowed_source_ip_ranges = " ++ networks ++ "50)], edge_proxy_mode = 'EDGE_PROXY_MODE_DIRECT'"));
    try expect_success(gateway("name = '" ++ "a" ** 38 ++ "', auth = InferenceGatewayAuth(weights_and_biases = InferenceWeightsAndBiasesAuth(enable_rate_limiting = True)), routing = InferenceGatewayRouting(body_based = InferenceBodyBasedRouting(api_type = 'API_TYPE_OPENAI')), " ++ zones_argument));
}

test "what a deployment runs" {
    try expect_failures(&.{
        .{ parts ++ "coreweave.inference_deployment(name = 'x', gateways = [], " ++ runtime ++ resources ++ model ++ autoscaling ++ ")", deployment_message ++ "gateways: the deployment needs a gateway" },
        .{ parts ++ "coreweave.inference_deployment(name = 'x', gateways = [gateway_x] * 2, " ++ runtime ++ resources ++ model ++ autoscaling ++ ")", deployment_message ++ "gateways[1]: the list has it already" },
        .{ parts ++ "coreweave.inference_deployment(name = 'x_', gateways = [gateway_x], " ++ runtime ++ resources ++ model ++ autoscaling ++ ")", deployment_message ++ "name: \"x_\"" ++ not_label },
        .{ deployment("runtime = InferenceRuntime(engine = ''), " ++ resources ++ model ++ autoscaling), deployment_message ++ "runtime.engine: \"\"" ++ not_text },
        .{ deployment("runtime = InferenceRuntime(engine = 'vllm', version = '0.8'), " ++ resources ++ model ++ autoscaling), deployment_message ++ "runtime.version: \"0.8\" is not a version with three numbers such as 0.8.5" },
        .{ deployment("runtime = InferenceRuntime(engine = 'vllm', engine_config = {'': 'a'}), " ++ resources ++ model ++ autoscaling), deployment_message ++ "runtime.engine_config: a key is empty" },
        .{ deployment("runtime = InferenceRuntime(engine = 'vllm', engine_env = {'A\\n': 'a'}), " ++ resources ++ model ++ autoscaling), deployment_message ++ "runtime.engine_env: a key has a control character, or is not UTF-8" },
        .{ deployment(runtime ++ "resources = InferenceResources(instance_type = 'a', gpu_count = 3), " ++ model ++ autoscaling), deployment_message ++ "resources.gpu_count: 3 is not 1, 2, 4, 8, 16, 32 or 64" },
        .{ deployment(runtime ++ resources ++ "model = InferenceModel(name = 'abc', bucket = files, path = 'a'), " ++ autoscaling), deployment_message ++ "model.name: the text needs 4 characters or more" },
        .{ deployment(runtime ++ resources ++ "model = InferenceModel(name = 'llama', bucket = files, path = ''), " ++ autoscaling), deployment_message ++ "model.path: \"\"" ++ not_text },
        .{ good_deployment("traffic = InferenceTraffic(weight = 1001)"), deployment_message ++ "traffic.weight: 1001 is not between 0 and 1000" },
        .{ good_deployment(hot_load ++ ", path_prefix = 'a/../b')"), deployment_message ++ "hot_load.path_prefix: \"a/../b\" is not a path such as runs/my-model, without a part \"..\"" },
        .{ good_deployment("") ++ "coreweave.inference_deployment(name = 'x', gateways = [gateway_x], " ++ runtime ++ resources ++ model ++ autoscaling ++ ")", "coreweave.inference_deployment: a.star:25:40 already declares one with the same name" },
    });
    try expect_success(good_deployment("traffic = InferenceTraffic(weight = 0), disabled = True, " ++ hot_load ++ ", path_prefix = 'runs')"));
}

test "how many replicas a deployment has" {
    try expect_failures(&.{
        .{ scaled("min = 0, max = 1"), deployment_message ++ "autoscaling.min: 0 is not between 1 and 4294967295" },
        .{ scaled("min = 2, max = 1"), deployment_message ++ "autoscaling.max: 1 is less than min, 2" },
        .{ scaled("min = 1, max = 1, priority = 101"), deployment_message ++ "autoscaling.priority: 101 is not between 0 and 100" },
        .{ scaled("min = 1, max = 1, concurrency = 0"), deployment_message ++ "autoscaling.concurrency: 0 is not between 1 and 4294967295" },
        .{ scaled("min = 1, max = 1, capacity_classes = ['CAPACITY_CLASS_RESERVED'] * 2"), deployment_message ++ "autoscaling.capacity_classes: the list has CAPACITY_CLASS_RESERVED twice" },
        .{ scaled("min = 1, max = 1, claims = claims"), deployment_message ++ "autoscaling.claims: 13 claims are more than 12" },
        .{ scaled("min = 1, max = 1, claims = [claims[0]] * 2"), deployment_message ++ "autoscaling.claims[1]: the list has it already" },
        .{ scaled("min = 1, max = 1, claims = claims[:1], capacity_classes = ['CAPACITY_CLASS_PREEMPTIBLE']"), deployment_message ++ "autoscaling.claims: capacity_classes needs CAPACITY_CLASS_RESERVED too" },
        .{ good_deployment("pd = InferencePrefillDecode(prefill_resources = InferenceResources(instance_type = 'a', gpu_count = 1), prefill_autoscaling = InferencePrefillAutoscaling(min = 1, max = 1))"), deployment_message ++ "pd: only the engine dynamo-vllm takes it" },
        .{ prefill("5", "min = 1, max = 1"), deployment_message ++ "pd.prefill_resources.gpu_count: 5 is not 1, 2, 4, 8, 16, 32 or 64" },
        .{ prefill("1", "min = 3, max = 2"), deployment_message ++ "pd.prefill_autoscaling.max: 2 is less than min, 3" },
    });
    try expect_success(scaled("min = 1, max = 1, priority = 100, concurrency = 1, claims = claims[:12], capacity_classes = ['CAPACITY_CLASS_PREEMPTIBLE', 'CAPACITY_CLASS_RESERVED']"));
    try expect_success(scaled("min = 1, max = 2, claims = claims[:1]"));
    try expect_success(prefill("64", "min = 2, max = 2, claims = claims[:12]"));
}

test "what a deployment can reach" {
    const ranges = "allowed_destination_ip_ranges";
    const start = "egress = InferenceEgress(mode = 'MODE_ALLOW_LIST', " ++ ranges ++ " = ";
    try expect_failures(&.{
        .{ good_deployment("egress = InferenceEgress(mode = 'MODE_ALLOW_LIST')"), deployment_message ++ "egress." ++ ranges ++ ": MODE_ALLOW_LIST needs a network" },
        .{ good_deployment("egress = InferenceEgress(mode = 'MODE_CLOSED', " ++ ranges ++ " = ['10.0.0.0/8'])"), deployment_message ++ "egress." ++ ranges ++ ": only MODE_ALLOW_LIST takes networks" },
        .{ good_deployment(start ++ networks ++ "51)])"), deployment_message ++ "egress." ++ ranges ++ ": 51 networks are more than 50" },
        .{ good_deployment(start ++ "['a'])"), deployment_message ++ "egress." ++ ranges ++ ": \"a\"" ++ not_block },
    });
    try expect_success(good_deployment(start ++ networks ++ "50)])"));
    try expect_success(good_deployment("egress = InferenceEgress(mode = 'MODE_OPEN')"));
}

test "a snapshot for a running deployment" {
    const full = "type = 'SNAPSHOT_TYPE_FULL', ";
    try expect_failures(&.{
        .{ good_deployment("") ++ "coreweave.inference_hot_load(deployment = served, identity = 'v1', " ++ full ++ ")", load_message ++ "deployment: x has no hot_load" },
        .{ load("identity = 'a/b', " ++ full), load_message ++ "identity: \"a/b\" is not one part of a path" },
        .{ load("identity = '" ++ "a" ** 129 ++ "', " ++ full), load_message ++ "identity: the text has 129 characters, and the limit is 128" },
        .{ load("identity = 'v1', type = 'SNAPSHOT_TYPE_INCREMENTAL'"), load_message ++ "type: SNAPSHOT_TYPE_INCREMENTAL needs incremental_snapshot_metadata" },
        .{ load("identity = 'v1', " ++ full ++ metadata), load_message ++ "incremental_snapshot_metadata: SNAPSHOT_TYPE_FULL takes none" },
        .{ load("identity = 'v1', " ++ full) ++ "\ncoreweave.inference_hot_load(deployment = served, identity = 'v1', " ++ full ++ ")", "coreweave.inference_hot_load: a.star:26:29 already declares one with the same deployment and identity" },
    });
    try expect_success(load("identity = '" ++ "a" ** 128 ++ "', " ++ full));
    try expect_success(load("identity = 'v1', type = 'SNAPSHOT_TYPE_INCREMENTAL', " ++ metadata));
}

test "the endpoints of the telemetry relay" {
    const not_slug = " is not a slug: 3 to 32 letters, digits and hyphens, with a letter or a digit at the start";
    const names = "slug = 'logs', display_name = 'Logs', ";
    try expect_failures(&.{
        .{ https_endpoint("slug = 'ab', display_name = 'a', endpoint = 'https://a.example'"), https_message ++ "slug: \"ab\"" ++ not_slug },
        .{ https_endpoint("slug = '" ++ "a" ** 33 ++ "', display_name = 'a', endpoint = 'https://a.example'"), https_message ++ "slug: \"" ++ "a" ** 33 ++ "\"" ++ not_slug },
        .{ https_endpoint("slug = 'logs', display_name = '" ++ "a" ** 129 ++ "', endpoint = 'https://a.example'"), https_message ++ "display_name: the text has 129 characters, and the limit is 128" },
        .{ https_endpoint(names ++ "endpoint = 'http://a.example'"), https_message ++ "endpoint: \"http://a.example\" is not a URL such as https://logs.example.com/ingest, with 2048 characters or fewer" },
        .{ https_endpoint(names ++ "endpoint = 'https://a.example', tls = TelemetryRelayTls(certificate_authority_data = 'PEM')"), https_message ++ "tls.certificate_authority_data: \"PEM\" is not a text in base 64" },
        .{ https_endpoint(names ++ "endpoint = 'https://a.example', tls = TelemetryRelayTls(certificate_authority_data = 'AAAA' * 16385)"), https_message ++ "tls.certificate_authority_data: the text has 65540 characters, and the limit is 65536" },
        .{ s3_endpoint(names ++ "uri = 'https://a.example', region = 'us-east-1'"), s3_message ++ "uri: \"https://a.example\" is not the URI of a bucket such as s3://logs/coreweave/, with 2048 characters or fewer" },
        .{ s3_endpoint(names ++ "uri = 's3://logs', region = '" ++ "a" ** 65 ++ "'"), s3_message ++ "region: the text has 65 characters, and the limit is 64" },
        .{ good_https_endpoint ++ s3_endpoint(names ++ "uri = 's3://logs', region = 'us-east-1'"), s3_message ++ "slug: an endpoint of the other type has \"logs\" already" },
        .{ good_s3_endpoint ++ https_endpoint("slug = 'archive', display_name = 'a', endpoint = 'https://a.example'"), https_message ++ "slug: an endpoint of the other type has \"archive\" already" },
        .{ good_https_endpoint ++ unnamed(good_https_endpoint), "coreweave.observability_telemetry_relay_endpoint_https: a.star:22:63 already declares one with the same slug" },
        .{ good_s3_endpoint ++ unnamed(good_s3_endpoint), "coreweave.observability_telemetry_relay_endpoint_s3: a.star:22:57 already declares one with the same slug" },
    });
    try expect_success(https_endpoint("slug = '" ++ "a" ** 32 ++ "', display_name = '" ++ "a" ** 128 ++ "', endpoint = 'https://a.example', compression = 'COMPRESSION_TYPE_GZIP', tls = TelemetryRelayTls(certificate_authority_data = 'AAAA' * 16384)"));
}

test "a pipeline of the telemetry relay" {
    const target = "it needs exactly one of endpoint_https or endpoint_s3";
    try expect_failures(&.{
        .{ pipeline("slug = 'a_b', endpoint_s3 = s3"), pipeline_message ++ "slug: \"a_b\" is not a slug: 3 to 65 letters, digits and hyphens, with a letter or a digit at the start" },
        .{ pipeline("slug = 'abc'"), "coreweave.observability_telemetry_relay_pipeline: " ++ target },
        .{ pipeline("slug = 'abc', endpoint_https = https, endpoint_s3 = s3"), "coreweave.observability_telemetry_relay_pipeline: " ++ target },
        .{ pipeline("slug = 'abc', endpoint_s3 = s3, zones = ['US-EAST-04A'] * 2"), pipeline_message ++ "zones: the list has US-EAST-04A twice" },
        .{ pipeline("slug = 'abc', endpoint_s3 = s3") ++ "\ncoreweave.observability_telemetry_relay_pipeline(slug = 'abc', source_slug = 'metrics', endpoint_https = https)", "coreweave.observability_telemetry_relay_pipeline: a.star:24:49 already declares one with the same slug" },
    });
    try expect_success(pipeline("slug = '" ++ "a" ** 65 ++ "', endpoint_https = https, zones = ['US-EAST-04A', 'US-EAST-04B']"));
}
