//! The message for each mistake in a sandbox runner of CoreWeave, and what is right at the edge of a rule.
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const message = "coreweave.sandbox_managed_runner: for parameter ";
const not_text = " is not a text with one or more characters, and none of them a control character";
const not_quantity = " is not a quantity of Kubernetes such as 500m or 8Gi";
const not_time = " is not a time in UTC such as 2027-01-01T00:00:00Z";

/// A cluster, and then a runner in it.
inline fn runner(comptime arguments: []const u8) []const u8 {
    return "net = coreweave.networking_vpc(name = 'x', zone = 'US-EAST-04A', disable_public_services = True, disable_public_access = True, vpc_prefixes = [VpcPrefix(name = str(i), value = '10.' + str(i) + '.0.0/16') for i in range(3)])\n" ++
        "cluster = coreweave.cks_cluster(name = 'x', zone = 'US-EAST-04A', vpc = net, version = 'v1.38', pod_cidr_name = '0', service_cidr_name = '1', internal_lb_cidr_names = ['2'])\n" ++
        "coreweave.sandbox_managed_runner(cluster = cluster, " ++ arguments ++ ")";
}

inline fn spec(comptime arguments: []const u8) []const u8 {
    return runner("runner_id = 'a', policy = SandboxPolicy(), spec = SandboxRunnerSpec(" ++ arguments ++ ")");
}

inline fn plane(comptime arguments: []const u8) []const u8 {
    return spec("data_plane = SandboxDataPlane(" ++ arguments ++ ")");
}

inline fn overrides(comptime arguments: []const u8) []const u8 {
    return spec("overrides = SandboxOverrides(" ++ arguments ++ ")");
}

inline fn window(comptime cron: []const u8, comptime seconds: []const u8) []const u8 {
    return spec("maintenance_policy = SandboxMaintenancePolicy(windows = [SandboxMaintenanceWindow(cron = '" ++ cron ++ "', duration_seconds = " ++ seconds ++ ")])");
}

inline fn exclusion(comptime start: []const u8, comptime end: []const u8) []const u8 {
    return spec("maintenance_policy = SandboxMaintenancePolicy(exclusions = [SandboxMaintenanceExclusion(start_time = '" ++ start ++ "', end_time = '" ++ end ++ "')])");
}

inline fn constraints(comptime arguments: []const u8) []const u8 {
    return runner("runner_id = 'a', policy = SandboxPolicy(constraints = SandboxConstraints(" ++ arguments ++ "))");
}

inline fn security(comptime arguments: []const u8) []const u8 {
    return constraints("security = SandboxSecurityConstraints(" ++ arguments ++ ")");
}

inline fn mapping(comptime arguments: []const u8) []const u8 {
    return security("runtime_class_mappings = [SandboxRuntimeClassMapping(" ++ arguments ++ ")]");
}

inline fn network(comptime list: []const u8, comptime rule: []const u8) []const u8 {
    return constraints("network = SandboxNetworkConstraints(" ++ list ++ " = [" ++ rule ++ "])");
}

inline fn egress(comptime arguments: []const u8) []const u8 {
    return network("allowed_egress", "SandboxEgressRule(" ++ arguments ++ ")");
}

inline fn clients(comptime cidrs: []const u8) []const u8 {
    return runner("runner_id = 'a', policy = SandboxPolicy(control_plane_access = SandboxControlPlaneAccess(source_ip_allowlist = SandboxSourceIpAllowlist(cidrs = " ++ cidrs ++ ")))");
}

test "the names of a runner" {
    try expect_failures(&.{
        .{ runner("runner_id = 'a'"), "coreweave.sandbox_managed_runner: missing argument for policy" },
        .{ runner("runner_id = '', policy = SandboxPolicy()"), message ++ "runner_id: \"\"" ++ not_text },
        .{ runner("runner_id = 'a', runner_group_id = '', policy = SandboxPolicy()"), message ++ "runner_group_id: \"\"" ++ not_text },
        .{ runner("runner_id = 'a', policy = SandboxPolicy(display_name = '')"), message ++ "policy.display_name: \"\"" ++ not_text },
        .{ runner("runner_id = 'a', policy = SandboxPolicy()") ++ "\ncoreweave.sandbox_managed_runner(runner_id = 'a', cluster = cluster, policy = SandboxPolicy())", "coreweave.sandbox_managed_runner: a.star:24:33 already declares one with the same runner_id" },
    });
    try expect_success(runner("runner_id = 'a', policy = SandboxPolicy(constraints = SandboxConstraints()), spec = SandboxRunnerSpec()"));
}

test "when CoreWeave can update a runner" {
    const policy = message ++ "spec.maintenance_policy.";
    const start = "2027-12-20T00:00:00Z";
    try expect_failures(&.{
        .{ window("@daily", "60"), policy ++ "windows[0].cron: \"@daily\" is not a cron expression with five fields such as 0 2 * * SAT" },
        .{ window("0 2 * * SAT", "59"), policy ++ "windows[0].duration_seconds: 59 is not between 60 and 604800" },
        .{ window("0 2 * * SAT", "604801"), policy ++ "windows[0].duration_seconds: 604801 is not between 60 and 604800" },
        .{ exclusion("2027-12-20", start), policy ++ "exclusions[0].start_time: \"2027-12-20\"" ++ not_time },
        .{ exclusion(start, "2027-12-32T00:00:00Z"), policy ++ "exclusions[0].end_time: \"2027-12-32T00:00:00Z\"" ++ not_time },
        .{ exclusion(start, start), policy ++ "exclusions[0].end_time: " ++ start ++ " is not after start_time, " ++ start },
    });
    try expect_success(window("0 2 * * SAT", "60"));
    try expect_success(window("0 2 * * SAT", "604800"));
    try expect_success(exclusion(start, "2027-12-20T00:00:01Z"));
}

test "how clients connect to the sandboxes" {
    const start = message ++ "spec.data_plane";
    try expect_failures(&.{
        .{ plane(""), start ++ ": it needs exactly one of disabled, cluster_ip, load_balancer or custom" },
        .{ plane("disabled = True, cluster_ip = SandboxClusterIp()"), start ++ ": it needs exactly one of disabled, cluster_ip, load_balancer or custom" },
        .{ plane("cluster_ip = SandboxClusterIp(annotations = {'': 'a'})"), start ++ ".cluster_ip.annotations: a key is empty" },
        .{ plane("load_balancer = SandboxLoadBalancer()"), "SandboxLoadBalancer: missing argument for scope" },
        .{ plane("load_balancer = SandboxLoadBalancer(scope = 'RUNNER_DATA_PLANE_SERVICE_SCOPE_PUBLIC', annotations = {'': 'a'})"), start ++ ".load_balancer.annotations: a key is empty" },
        .{ plane("load_balancer = SandboxLoadBalancer(scope = 'RUNNER_DATA_PLANE_SERVICE_SCOPE_PUBLIC', source_ranges = ['10.0.0.0'])"), start ++ ".load_balancer.source_ranges: \"10.0.0.0\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/48" },
        .{ plane("load_balancer = SandboxLoadBalancer(scope = 'RUNNER_DATA_PLANE_SERVICE_SCOPE_PUBLIC', hostname = 'a b')"), start ++ ".load_balancer.hostname: \"a b\" is not a domain name such as sandboxes.example.com, without a dot at its end" },
        .{ plane("custom = SandboxCustomDataPlane(advertised_uri = 'sandboxes.example.com')"), start ++ ".custom.advertised_uri: \"sandboxes.example.com\" is not a URI with a scheme such as https://sandboxes.example.com" },
        .{ plane("custom = SandboxCustomDataPlane(advertised_uri = 'https://a.example', service_annotations = {'': 'a'})"), start ++ ".custom.service_annotations: a key is empty" },
    });
    try expect_success(plane("disabled = True"));
    try expect_success(plane("cluster_ip = SandboxClusterIp()"));
    // An annotation can have a certificate.
    const certificate = "{'a': '-----BEGIN CERTIFICATE-----\\n'})";
    try expect_success(plane("cluster_ip = SandboxClusterIp(annotations = " ++ certificate));
    try expect_success(plane("load_balancer = SandboxLoadBalancer(scope = 'RUNNER_DATA_PLANE_SERVICE_SCOPE_PRIVATE', annotations = " ++ certificate));
    try expect_success(plane("custom = SandboxCustomDataPlane(advertised_uri = 'https://a.example', service_annotations = " ++ certificate));
    try expect_success(plane("load_balancer = SandboxLoadBalancer(scope = 'RUNNER_DATA_PLANE_SERVICE_SCOPE_PRIVATE', source_ranges = ['10.0.0.0/8'], external_traffic_policy = 'RUNNER_DATA_PLANE_EXTERNAL_TRAFFIC_POLICY_LOCAL')"));
}

test "the Pods of a runner" {
    const start = message ++ "spec.overrides.";
    try expect_failures(&.{
        .{ overrides("affinity = '[]'"), start ++ "affinity: \"[]\" is not the JSON text of an object" },
        .{ overrides("node_selector = {'': 'a'}"), start ++ "node_selector: a key is empty" },
        .{ overrides("annotations = {'': 'a'}"), start ++ "annotations: a key is empty" },
        .{ overrides("labels = {'': 'a'}"), start ++ "labels: a key is empty" },
        .{ overrides("tolerations = [SandboxToleration(key = '')]"), start ++ "tolerations[0].key: \"\"" ++ not_text },
        .{ overrides("resources = SandboxRunnerResources(cpu_request = 'one')"), start ++ "resources.cpu_request: \"one\"" ++ not_quantity },
        .{ overrides("scaling = SandboxScaling(min_replicas = 3, max_replicas = 2)"), start ++ "scaling.max_replicas: 2 is less than min_replicas, 3" },
    });
    try expect_success(overrides("affinity = '{\"nodeAffinity\": {}}', tolerations = [SandboxToleration(operator = 'Exists')], resources = SandboxRunnerResources(cpu_request = '500m', memory_limit = '8Gi'), args = ['--a'], scaling = SandboxScaling(min_replicas = 3, max_replicas = 0)"));
    try expect_success(overrides("scaling = SandboxScaling(min_replicas = 3, max_replicas = 3)"));
    try expect_success(overrides("annotations = {'a': '-----BEGIN CERTIFICATE-----\\n'}"));
}

test "the clients of the sandboxes" {
    const start = message ++ "policy.control_plane_access.source_ip_allowlist.cidrs: ";
    const blocks = "['10.0.' + str(i) + '.0/24' for i in range(256)]";
    try expect_failures(&.{
        .{ clients("['10.0.0.1/8']"), start ++ "10.0.0.1/8 does not start at the first address of its block" },
        .{ clients("['::ffff:a00:0/104']"), start ++ "write ::ffff:a00:0/104 as an IPv4 block" },
        .{ clients("['2001:0db8::/32']"), start ++ "write 2001:0db8::/32 as 2001:db8::/32" },
        .{ clients("['10.1.0.0/16', '10.0.0.0/8']"), start ++ "10.1.0.0/16 is in 10.0.0.0/8 already" },
        .{ clients("['10.0.0.0/8', '10.1.0.0/16']"), start ++ "10.1.0.0/16 is in 10.0.0.0/8 already" },
        .{ clients("['2001:db8::/32', '2001:db8::/32']"), start ++ "the list has 2001:db8::/32 twice" },
        .{ clients(blocks ++ " + ['10.1.0.0/24']"), start ++ "257 networks are more than 256" },
    });
    try expect_success(clients(blocks));
    try expect_success(clients("[]"));
}

test "the limits of a sandbox" {
    const start = message ++ "policy.constraints.";
    try expect_failures(&.{
        .{ constraints("resources = SandboxResourceConstraints(max_cpu = '-1')"), start ++ "resources.max_cpu: \"-1\"" ++ not_quantity },
        .{ constraints("image = SandboxImageConstraints(allowed_images = [''])"), start ++ "image.allowed_images: \"\"" ++ not_text },
        .{ constraints("instance = SandboxInstanceConstraints(allowed_instance_types = [''])"), start ++ "instance.allowed_instance_types: \"\"" ++ not_text },
        .{ constraints("lifecycle = SandboxLifecycleConstraints(default_lifetime_seconds = 2592001)"), start ++ "lifecycle.default_lifetime_seconds: 2592001 is not between 0 and 2592000" },
        .{ constraints("metadata = SandboxMetadataConstraints(denied_annotation_prefixes = [''])"), start ++ "metadata.denied_annotation_prefixes: \"\"" ++ not_text },
        .{ constraints("volumes = SandboxVolumeConstraints(max_size = '')"), start ++ "volumes.max_size: \"\"" ++ not_quantity },
    });
    try expect_success(constraints("resources = SandboxResourceConstraints(max_cpu = '1.5', max_memory = '1e3', max_gpu_count = 0), lifecycle = SandboxLifecycleConstraints(default_lifetime_seconds = 2592000), volumes = SandboxVolumeConstraints(max_size = '10Gi')"));
}

test "the runtime classes of a sandbox" {
    const start = message ++ "policy.constraints.security.";
    const cpu = "SandboxRuntimeClassMapping(runtime_class = 'RUNTIME_CLASS_CPU_DEFAULT', node_default = True)";
    try expect_failures(&.{
        .{ security("allowed_runtime_classes = ['a'], default_cpu_runtime_class = 'b'"), start ++ "default_cpu_runtime_class: allowed_runtime_classes has no \"b\"" },
        .{ security("allowed_runtime_classes = ['a'], default_gpu_runtime_class = 'b'"), start ++ "default_gpu_runtime_class: allowed_runtime_classes has no \"b\"" },
        .{ security("allowed_runtime_classes = ['a'], runtime_class_mappings = [" ++ cpu ++ "]"), start ++ "runtime_class_mappings: it replaces allowed_runtime_classes, default_cpu_runtime_class and default_gpu_runtime_class" },
        .{ security("runtime_class_mappings = [" ++ cpu ++ ", " ++ cpu ++ "]"), start ++ "runtime_class_mappings[1].runtime_class: the list has RUNTIME_CLASS_CPU_DEFAULT already" },
        .{ mapping("runtime_class = 'RUNTIME_CLASS_GPU_DEFAULT'"), start ++ "runtime_class_mappings[0]: it needs exactly one of kubernetes_runtime_class_name or node_default" },
        .{ mapping("runtime_class = 'RUNTIME_CLASS_CPU_NESTED_VIRT', node_default = True"), start ++ "runtime_class_mappings[0].node_default: only RUNTIME_CLASS_CPU_DEFAULT and RUNTIME_CLASS_GPU_DEFAULT take it" },
        .{ mapping("runtime_class = 'RUNTIME_CLASS_GPU_DEFAULT', kubernetes_runtime_class_name = 'Kata'"), start ++ "runtime_class_mappings[0].kubernetes_runtime_class_name: \"Kata\" is not a name of Kubernetes: lowercase letters, digits, hyphens and dots, with a letter or a digit at each end of each part" },
    });
    try expect_success(security("allowed_runtime_classes = ['a'], default_cpu_runtime_class = 'a'"));
    try expect_success(security("default_cpu_runtime_class = 'a'"));
    try expect_success(security("runtime_class_mappings = [" ++ cpu ++ ", SandboxRuntimeClassMapping(runtime_class = 'RUNTIME_CLASS_CPU_NESTED_VIRT', kubernetes_runtime_class_name = 'kata')]"));
}

test "the networks of a sandbox" {
    const start = message ++ "policy.constraints.network.";
    const one = "it needs exactly one of any, cidr, tenant, selector or https_hostname";
    try expect_failures(&.{
        .{ egress(""), start ++ "allowed_egress[0]: " ++ one },
        .{ egress("any = True, tenant = 'TENANT_SCOPE_SAME_ORG'"), start ++ "allowed_egress[0]: " ++ one },
        .{ network("allowed_ingress", "SandboxIngressRule()"), start ++ "allowed_ingress[0]: it needs exactly one of any, cidr or tenant" },
        .{ network("default_ingress", "SandboxIngressRule()"), start ++ "default_ingress[0]: it needs exactly one of any, cidr or tenant" },
        .{ egress("cidr = SandboxCidr(cidr = '10.0.0.1/8')"), start ++ "allowed_egress[0].cidr.cidr: 10.0.0.1/8 does not start at the first address of its block" },
        .{ egress("cidr = SandboxCidr(cidr = '2001:DB8::/32')"), start ++ "allowed_egress[0].cidr.cidr: write 2001:DB8::/32 as 2001:db8::/32" },
        .{ egress("cidr = SandboxCidr(cidr = '10.0.0.0/8', cidr_except = ['x'])"), start ++ "allowed_egress[0].cidr.cidr_except: \"x\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/48" },
        .{ egress("cidr = SandboxCidr(cidr = '10.0.0.0/8', cidr_except = ['11.0.0.0/16'])"), start ++ "allowed_egress[0].cidr.cidr_except: 11.0.0.0/16 is not in 10.0.0.0/8" },
        .{ egress("selector = SandboxSelector(pod_labels = {})"), start ++ "allowed_egress[0].selector.pod_labels: the selector needs a label" },
        .{ egress("selector = SandboxSelector(pod_labels = {'': 'a'})"), start ++ "allowed_egress[0].selector.pod_labels: a key is empty" },
        .{ egress("selector = SandboxSelector(pod_labels = {'a': 'b'}, namespace_labels = {'': 'a'})"), start ++ "allowed_egress[0].selector.namespace_labels: a key is empty" },
        .{ egress("https_hostname = 'https://a.example'"), start ++ "allowed_egress[0].https_hostname: \"https://a.example\" is not a host name such as api.example.com, *.example.com or *" },
        .{ egress("any = True, https_hostname_except = ['a.example']"), start ++ "allowed_egress[0].https_hostname_except: it needs https_hostname" },
        .{ network("default_egress", "SandboxEgressRule(https_hostname = 'a.example')"), start ++ "default_egress[0].https_hostname: only allowed_egress takes it" },
        .{ network("default_egress", "SandboxEgressRule()"), start ++ "default_egress[0]: " ++ one },
        .{ egress("any = True, ports = [SandboxPort(port = 0)]"), start ++ "allowed_egress[0].ports[0].port: 0 is not between 1 and 65535" },
        .{ egress("any = True, ports = [SandboxPort(port = 443, end_port = 442)]"), start ++ "allowed_egress[0].ports[0].end_port: 442 is less than port, 443" },
        .{ network("allowed_ingress", "SandboxIngressRule(any = True, ports = [SandboxPort(port = 443, end_port = 442)])"), start ++ "allowed_ingress[0].ports[0].end_port: 442 is less than port, 443" },
    });
    try expect_success(egress("https_hostname = '*', https_hostname_except = ['*.example.com'], ports = [SandboxPort(port = 443, end_port = 443, protocol = 'TCP')]"));
    try expect_success(egress("cidr = SandboxCidr(cidr = '10.0.0.0/8', cidr_except = ['10.0.0.0/8', '10.1.0.0/16'])"));
    try expect_success(egress("selector = SandboxSelector(pod_labels = {'a': 'b'})"));
    try expect_success(network("default_ingress", "SandboxIngressRule(tenant = 'TENANT_SCOPE_SAME_USER')"));
}
