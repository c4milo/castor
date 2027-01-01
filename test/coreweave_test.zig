//! The message for each mistake in a resource of CoreWeave, and the resources that are right at the edge of a rule.
const std = @import("std");
const support = @import("mistake_support.zig");

const expect_failure = support.expect_failure;
const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

/// The function and the start of each message about a VPC.
const vpc_message = "coreweave.networking_vpc: for parameter ";
const cluster_message = "coreweave.cks_cluster: for parameter ";
const bucket_message = "coreweave.object_storage_bucket: for parameter ";
const lifecycle_message = "coreweave.object_storage_bucket_lifecycle_configuration: for parameter ";
const policy_message = "coreweave.object_storage_bucket_policy: for parameter ";

/// A call that declares a VPC with more arguments.
inline fn vpc(comptime arguments: []const u8) []const u8 {
    return "coreweave.networking_vpc(name = 'x', zone = 'US-EAST-04A', disable_public_services = True, disable_public_access = True, " ++ arguments ++ ")";
}

inline fn host_prefix(comptime arguments: []const u8) []const u8 {
    return vpc("host_prefixes = [HostPrefix(name = 'x', " ++ arguments ++ ")]");
}

/// A call that declares a VPC with nine prefixes, and then a cluster in it.
inline fn cluster(comptime arguments: []const u8) []const u8 {
    return "net = " ++ vpc("vpc_prefixes = [VpcPrefix(name = name, value = value) for name, value in {'pod': '10.0.0.0/13', 'service': '10.16.0.0/22', 'lb': '10.32.4.0/22', 'free': '10.33.0.0/22', 'pod6': '2001:db8:1::/48', 'service6': '2001:db8:2::/108', 'lb6': '2001:db8:3::/64'}.items()] + [VpcPrefix(name = 'private', value = '10.34.0.0/24', type = 'PRIVATE_ACCESS'), VpcPrefix(name = 'private6', value = '2001:db8:4::/64', type = 'PRIVATE_ACCESS')]") ++
        "\ncoreweave.cks_cluster(vpc = net, " ++ arguments ++ ")";
}

const cluster_base = "name = 'x', zone = 'US-EAST-04A', version = 'v1.38', ";
const cluster_prefixes = "pod_cidr_name = 'pod', service_cidr_name = 'service', internal_lb_cidr_names = ['lb'], ";

inline fn good_cluster(comptime arguments: []const u8) []const u8 {
    return cluster(cluster_base ++ cluster_prefixes ++ arguments);
}

const bucket = "files = coreweave.object_storage_bucket(name = 'files', zone = 'US-EAST-04A')\n";

inline fn lifecycle(comptime rules: []const u8) []const u8 {
    return bucket ++ "coreweave.object_storage_bucket_lifecycle_configuration(bucket = files, rule = [" ++ rules ++ "])";
}

/// A configuration with one rule, whose filter is every object.
inline fn lifecycle_rule(comptime arguments: []const u8) []const u8 {
    return lifecycle("ObjectStorageLifecycleRule(status = 'Enabled', filter = ObjectStorageLifecycleFilter(), " ++ arguments ++ ")");
}

inline fn lifecycle_filter(comptime arguments: []const u8) []const u8 {
    return lifecycle("ObjectStorageLifecycleRule(status = 'Enabled', expiration = ObjectStorageLifecycleExpiration(days = 1), filter = ObjectStorageLifecycleFilter(" ++ arguments ++ "))");
}

inline fn policy(comptime statements: []const u8) []const u8 {
    return bucket ++ "coreweave.object_storage_bucket_policy(bucket = files, statement = [" ++ statements ++ "])";
}

const user = "principal = {'CW': ['arn:aws:iam::a1:coreweave/u']}, ";
const everyone = "principal = {'CW': ['*']}, ";
const read = "action = ['s3:GetObject'], resource = ['arn:aws:s3:::files/*'], ";

inline fn allow(comptime arguments: []const u8) []const u8 {
    return policy("BucketPolicyStatement(effect = 'Allow', " ++ arguments ++ ")");
}

test "the name and the zone of a VPC" {
    const long = "a" ** 31;
    const start = "coreweave.networking_vpc(disable_public_services = True, disable_public_access = True, ";
    try expect_failures(&.{
        .{ start ++ "name = '', zone = 'US-EAST-04A')", vpc_message ++ "name: the text is empty" },
        .{ start ++ "name = '" ++ long ++ "', zone = 'US-EAST-04A')", vpc_message ++ "name: the text has 31 characters, and the limit is 30" },
        .{ "coreweave.networking_vpc(name = 'x', zone = 'US-EAST-04A', disable_public_access = True)", "coreweave.networking_vpc: missing argument for disable_public_services" },
        .{ "coreweave.networking_vpc(name = 'x', zone = 'US-EAST-04A', disable_public_services = True)", "coreweave.networking_vpc: missing argument for disable_public_access" },
        .{ "[" ++ vpc("") ++ " for i in range(2)]", "coreweave.networking_vpc: a.star:22:26 already declares one with the same name and zone" },
    });
    try expect_success(start ++ "name = '" ++ long[0..30] ++ "', zone = 'US-EAST-04A')");
    try expect_success("[" ++ start ++ "name = 'x', zone = zone) for zone in ['US-EAST-04A', 'US-EAST-04B']]");
}

test "the host prefixes of a VPC" {
    try expect_failures(&.{
        .{ host_prefix("type = 'PRIMARY', prefixes = []"), vpc_message ++ "host_prefixes[0].prefixes: the host prefix needs a block" },
        .{ host_prefix("type = 'PRIMARY', prefixes = ['10.0.0.0']"), vpc_message ++ "host_prefixes[0].prefixes: \"10.0.0.0\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/48" },
        .{ host_prefix("type = 'PRIMARY', prefixes = ['10.0.0.0/18', '2001:db8::/52']"), vpc_message ++ "host_prefixes[0].prefixes: 2001:db8::/52 is smaller than /51, the smallest IPv6 block of a host prefix" },
        .{ host_prefix("type = 'ROUTED', prefixes = ['10.0.0.0/18', '2001:db8::/48']"), vpc_message ++ "host_prefixes[0].prefixes: a host prefix of the type ROUTED cannot have both IPv4 and IPv6" },
        .{ host_prefix("type = 'ROUTED', prefixes = ['2001:db8::/48']"), vpc_message ++ "host_prefixes: 0 have the type PRIMARY, and a VPC has exactly one" },
        .{ vpc("host_prefixes = [HostPrefix(name = '', type = 'PRIMARY', prefixes = ['10.0.0.0/18'])]"), vpc_message ++ "host_prefixes[0].name: \"\" is not a text with one or more characters, and none of them a control character" },
        .{ vpc("host_prefixes = [HostPrefix(name = name, type = 'PRIMARY', prefixes = ['10.0.0.0/18']) for name in ['a', 'b']]"), vpc_message ++ "host_prefixes: 2 have the type PRIMARY, and a VPC has exactly one" },
    });
    try expect_success(host_prefix("type = 'PRIMARY', prefixes = ['10.0.0.0/18', '2001:db8::/51']"));
}

test "how a Node gets its part of a host prefix" {
    try expect_failures(&.{
        .{ host_prefix("type = 'PRIMARY', prefixes = ['10.0.0.0/18'], ipam = HostPrefixIpam(prefix_length = 24)"), vpc_message ++ "host_prefixes[0].ipam: a host prefix of the type PRIMARY takes none" },
        .{ host_prefix("type = 'ROUTED', prefixes = ['2001:db8::/48'], ipam = HostPrefixIpam(prefix_length = 47)"), vpc_message ++ "host_prefixes[0].ipam.prefix_length: a Node cannot get a /47 from 2001:db8::/48" },
        .{ host_prefix("type = 'ROUTED', prefixes = ['10.0.0.0/18'], ipam = HostPrefixIpam(prefix_length = 33)"), vpc_message ++ "host_prefixes[0].ipam.prefix_length: a Node cannot get a /33 from 10.0.0.0/18" },
        .{ host_prefix("type = 'ATTACHED', prefixes = ['10.0.0.0/18'], ipam = HostPrefixIpam(prefix_length = 24, gateway_address_policy = 'EUI64')"), vpc_message ++ "host_prefixes[0].ipam.gateway_address_policy: EUI64 is only for IPv6, and 10.0.0.0/18 is IPv4" },
        .{ host_prefix("type = 'ROUTED', prefixes = ['2001:db8::/48'], ipam = HostPrefixIpam(prefix_length = 64, gateway_address_policy = 'FIRST_IP')"), vpc_message ++ "host_prefixes[0].ipam.gateway_address_policy: only a host prefix of the type ATTACHED takes it" },
    });
    try expect_success(vpc(
        \\host_prefixes = [
        \\    HostPrefix(name = 'a', type = 'PRIMARY', prefixes = ['10.0.0.0/18']),
        \\    HostPrefix(name = 'b', type = 'ROUTED', prefixes = ['2001:db8:1::/48'], ipam = HostPrefixIpam(prefix_length = 48)),
        \\    HostPrefix(name = 'c', type = 'ATTACHED', prefixes = ['2001:db8:2::/48'], ipam = HostPrefixIpam(prefix_length = 128, gateway_address_policy = 'EUI64')),
        \\]
    ));
}

test "the prefixes for the workloads of a VPC" {
    try expect_failures(&.{
        .{ vpc("vpc_prefixes = [VpcPrefix(name = '" ++ "a" ** 31 ++ "', value = '10.0.0.0/13')]"), vpc_message ++ "vpc_prefixes[0].name: the text has 31 characters, and the limit is 30" },
        .{ vpc("vpc_prefixes = [VpcPrefix(name = 'a', value = '10.0.0.0/33')]"), vpc_message ++ "vpc_prefixes[0].value: \"10.0.0.0/33\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/48" },
        .{ vpc("vpc_prefixes = [VpcPrefix(name = 'a', value = '100.127.255.0/24')]"), vpc_message ++ "vpc_prefixes[0].value: 100.127.255.0/24 has addresses of 100.64.0.0/10, which CoreWeave does not allow" },
        .{ vpc("vpc_prefixes = [VpcPrefix(name = 'a', value = '100.0.0.0/8')]"), vpc_message ++ "vpc_prefixes[0].value: 100.0.0.0/8 has addresses of 100.64.0.0/10, which CoreWeave does not allow" },
        .{ vpc("vpc_prefixes = [VpcPrefix(name = 'a', value = '100.64.0.1/8')]"), vpc_message ++ "vpc_prefixes[0].value: 100.64.0.1/8 has addresses of 100.64.0.0/10, which CoreWeave does not allow" },
        .{ vpc("vpc_prefixes = [VpcPrefix(name = 'a', value = '10.0.0.0/24'), VpcPrefix(name = 'a', value = '10.0.1.0/24')]"), vpc_message ++ "vpc_prefixes[1].name: the list has \"a\" already" },
    });
    try expect_success(vpc("vpc_prefixes = [VpcPrefix(name = 'a', value = '100.128.0.0/16'), VpcPrefix(name = 'pod cidr', value = '2001:db8::/48', type = 'POD')]"));
    // CoreWeave takes any address of the block here.
    try expect_success(vpc("vpc_prefixes = [VpcPrefix(name = 'a', value = '10.7.0.1/13'), VpcPrefix(name = 'b', value = '2001:DB8::1/48')]"));
}

test "the DNS settings of a VPC" {
    try expect_failures(&.{
        .{ vpc("dns = DhcpDns()"), vpc_message ++ "dns: it needs servers or search_domains" },
        .{ vpc("dns = DhcpDns(servers = ['example.com'])"), vpc_message ++ "dns.servers: \"example.com\" is not an IP address such as 10.0.0.2" },
        .{ vpc("dns = DhcpDns(servers = ['10.0.0.2', '10.0.0.2'])"), vpc_message ++ "dns.servers: the list has 10.0.0.2 twice" },
        .{ vpc("dns = DhcpDns(search_domains = ['example.com.'])"), vpc_message ++ "dns.search_domains: \"example.com.\" is not a domain name such as corp.example.com, without a dot at its end" },
        .{ vpc("dns = DhcpDns(search_domains = ['a_b.example.com'])"), vpc_message ++ "dns.search_domains: \"a_b.example.com\" is not a domain name such as corp.example.com, without a dot at its end" },
        .{ vpc("dns = DhcpDns(search_domains = ['a.example', 'a.example'])"), vpc_message ++ "dns.search_domains: the list has a.example twice" },
        .{ vpc("dns = DhcpDns(search_domains = [str(i) + '.example' for i in range(101)])"), vpc_message ++ "dns.search_domains: 101 domains are more than 100" },
    });
    try expect_success(vpc("dns = DhcpDns(servers = ['10.0.0.2', '2001:db8::2'], search_domains = [str(i) + '.example' for i in range(100)])"));
}

test "the name, the zone and the version of a cluster" {
    const name_rule = " is not a cluster name: 1 to 30 lowercase letters, digits and hyphens, with a letter or a digit at each end";
    try expect_failures(&.{
        .{ cluster("name = 'Training', zone = 'US-EAST-04A', version = 'v1.38', " ++ cluster_prefixes), cluster_message ++ "name: \"Training\"" ++ name_rule },
        .{ cluster("name = 'x', zone = 'US-EAST-04B', version = 'v1.38', " ++ cluster_prefixes), cluster_message ++ "vpc: x is in US-EAST-04A, and not in US-EAST-04B" },
        .{ cluster("name = 'x', zone = 'US-EAST-04A', version = 'v1.38.2', " ++ cluster_prefixes), cluster_message ++ "version: \"v1.38.2\" is not a minor version of Kubernetes such as v1.38" },
        .{ good_cluster("") ++ "\ncoreweave.cks_cluster(vpc = net, " ++ cluster_base ++ cluster_prefixes ++ ")", "coreweave.cks_cluster: a.star:23:22 already declares one with the same name and zone" },
    });
    try expect_success(good_cluster(""));
}

test "the prefixes that a cluster uses" {
    const version_6 = "need each other";
    const names_6 = "pod_cidr_name_v6, service_cidr_name_v6 and internal_lb_cidr_names_v6 " ++ version_6;
    try expect_failures(&.{
        .{ cluster(cluster_base ++ "pod_cidr_name = 'pods', service_cidr_name = 'service', internal_lb_cidr_names = ['lb']"), cluster_message ++ "pod_cidr_name: the VPC x has no prefix with the name \"pods\" in vpc_prefixes" },
        .{ cluster(cluster_base ++ "pod_cidr_name = 'pod', service_cidr_name = 'service6', internal_lb_cidr_names = ['lb']"), cluster_message ++ "service_cidr_name: the prefix \"service6\" is IPv6, and not IPv4" },
        .{ cluster(cluster_base ++ "pod_cidr_name = 'pod', service_cidr_name = 'pod', internal_lb_cidr_names = ['lb']"), cluster_message ++ "pod_cidr_name: the cluster uses the prefix \"pod\" twice" },
        .{ cluster(cluster_base ++ "pod_cidr_name = 'pod', service_cidr_name = 'service', internal_lb_cidr_names = []"), cluster_message ++ "internal_lb_cidr_names: the cluster needs a prefix for its internal load balancers" },
        .{ cluster(cluster_base ++ "pod_cidr_name = 'pod', service_cidr_name = 'service', internal_lb_cidr_names = ['lb', 'lb']"), cluster_message ++ "internal_lb_cidr_names[0]: the cluster uses the prefix \"lb\" twice" },
        .{ good_cluster("pod_cidr_name_v6 = 'pod6'"), "coreweave.cks_cluster: " ++ names_6 },
        .{ good_cluster("internal_lb_cidr_names_v6 = ['lb6']"), "coreweave.cks_cluster: " ++ names_6 },
        .{ good_cluster("pod_cidr_name_v6 = 'pod6', service_cidr_name_v6 = 'service6'"), cluster_message ++ "internal_lb_cidr_names_v6: the cluster needs a prefix for its internal load balancers" },
        .{ good_cluster("pod_cidr_name_v6 = 'free', service_cidr_name_v6 = 'service6', internal_lb_cidr_names_v6 = ['lb6']"), cluster_message ++ "pod_cidr_name_v6: the prefix \"free\" is IPv4, and not IPv6" },
        .{ good_cluster("pod_cidr_name_v6 = 'pod6', service_cidr_name_v6 = 'service6', internal_lb_cidr_names_v6 = ['lb6', 'pod6']"), cluster_message ++ "pod_cidr_name_v6: the cluster uses the prefix \"pod6\" twice" },
    });
    try expect_success(good_cluster("pod_cidr_name_v6 = 'pod6', service_cidr_name_v6 = 'service6', internal_lb_cidr_names_v6 = ['lb6']"));
}

test "the Kubernetes API server of a cluster" {
    try expect_failures(&.{
        .{ good_cluster("additional_server_sans = [str(i) + '.example' for i in range(11)]"), cluster_message ++ "additional_server_sans: 11 names are more than 10" },
        .{ good_cluster("additional_server_sans = ['a.example', 'a.example']"), cluster_message ++ "additional_server_sans[1]: the list has it already" },
        .{ good_cluster("audit_policy = 'apiVersion: v1'"), cluster_message ++ "audit_policy: \"apiVersion: v1\" is not a text in base 64" },
        .{ good_cluster("node_port_range = NodePortRange(start = 0, end = 32767)"), cluster_message ++ "node_port_range.start: 0 is not between 1 and 65535" },
        .{ good_cluster("node_port_range = NodePortRange(start = 30000, end = 65536)"), cluster_message ++ "node_port_range.end: 65536 is not between 1 and 65535" },
        .{ good_cluster("node_port_range = NodePortRange(start = 30000, end = 29999)"), cluster_message ++ "node_port_range.end: 29999 is less than start, 30000" },
        .{ good_cluster("oidc = Oidc(issuer_url = 'login.example.com', client_id = 'x')"), cluster_message ++ "oidc.issuer_url: \"login.example.com\" is not a URL such as https://example.com" },
        .{ good_cluster("oidc = Oidc(issuer_url = 'https://login.example.com', client_id = '')"), cluster_message ++ "oidc.client_id: \"\" is not a text with one or more characters, and none of them a control character" },
        .{ good_cluster("authn_webhook = ClusterWebhook(server = 'x')"), cluster_message ++ "authn_webhook.server: \"x\" is not a URL such as https://example.com" },
        .{ good_cluster("authz_webhook = ClusterWebhook(server = 'https://x.example', ca = 'PEM')"), cluster_message ++ "authz_webhook.ca: \"PEM\" is not a text in base 64" },
    });
    try expect_success(good_cluster(
        \\additional_server_sans = [str(i) + '.example' for i in range(10)],
        \\audit_policy = 'YQ==',
        \\node_port_range = NodePortRange(start = 1, end = 65535),
        \\oidc = Oidc(issuer_url = 'https://login.example.com', client_id = 'x', ca = 'YQ==', signing_algs = ['SIGNING_ALGORITHM_RS256']),
        \\authn_webhook = ClusterWebhook(server = 'https://x.example'),
    ));
    try expect_success(good_cluster("node_port_range = NodePortRange(start = 30000, end = 30000)"));
}

test "who can reach a cluster" {
    const public = cluster_message ++ "kube_api_access.public.";
    const private = cluster_message ++ "private_access";
    try expect_failures(&.{
        .{ good_cluster("kube_api_access = KubeApiAccess(public = KubeApiPublicAccess(allow_cidrs = ['10.0.0.1/8']))"), public ++ "allow_cidrs: 10.0.0.1/8 does not start at the first address of its block" },
        .{ good_cluster("kube_api_access = KubeApiAccess(public = KubeApiPublicAccess(allow_cidrs = ['10.0.0.0/8', '10.0.0.0/8']))"), public ++ "allow_cidrs: the list has 10.0.0.0/8 twice" },
        .{ good_cluster("kube_api_access = KubeApiAccess(public = KubeApiPublicAccess(allow_cidrs = [], deny_cidrs = ['x']))"), public ++ "deny_cidrs: \"x\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/48" },
        .{ good_cluster("private_access = ClusterPrivateAccess()"), private ++ ": it needs prefix_name_ipv4 or prefix_name_ipv6" },
        .{ good_cluster("private_access = ClusterPrivateAccess(prefix_name_ipv4 = 'x')"), private ++ ".prefix_name_ipv4: the VPC x has no prefix with the name \"x\" in vpc_prefixes" },
        .{ good_cluster("private_access = ClusterPrivateAccess(prefix_name_ipv4 = 'private6')"), private ++ ".prefix_name_ipv4: the prefix \"private6\" is IPv6, and not IPv4" },
        .{ good_cluster("private_access = ClusterPrivateAccess(prefix_name_ipv6 = 'lb6')"), private ++ ".prefix_name_ipv6: the prefix \"lb6\" does not have the type PRIVATE_ACCESS" },
        .{ good_cluster("tailscale = ClusterTailscale(client_id = ' ')"), cluster_message ++ "tailscale.client_id: \" \" is not a text with 255 characters or fewer, and not only white space" },
    });
    try expect_success(good_cluster("kube_api_access = KubeApiAccess(public = KubeApiPublicAccess(allow_cidrs = [], deny_cidrs = ['2001:db8::/32'])), private_access = ClusterPrivateAccess(prefix_name_ipv4 = 'private', prefix_name_ipv6 = 'private6'), tailscale = ClusterTailscale(client_id = '" ++ "a" ** 255 ++ "')"));
}

test "the kubelet and the storage of a cluster" {
    try expect_failures(&.{
        .{ good_cluster("kubelet = 'maxPods: 100'"), cluster_message ++ "kubelet: \"maxPods: 100\" is not the JSON text of an object" },
        .{ good_cluster("kubelet = '{ }'"), cluster_message ++ "kubelet: the object is empty" },
        .{ good_cluster("shared_storage_cluster = net"), "coreweave.cks_cluster: for parameter shared_storage_cluster: got NetworkingVpc, want CksCluster | None" },
    });
    try expect_success(good_cluster("kubelet = '{\"maxPods\": 100}'"));
    // The first cluster keeps the storage, and a second one uses it too.
    try expect_success("net = " ++ vpc("vpc_prefixes = [VpcPrefix(name = str(i), value = '10.' + str(i) + '.0.0/16') for i in range(3)]") ++
        "\nfirst = coreweave.cks_cluster(name = 'a', vpc = net, zone = 'US-EAST-04A', version = 'v1.38', pod_cidr_name = '0', service_cidr_name = '1', internal_lb_cidr_names = ['2'])" ++
        "\ncoreweave.cks_cluster(name = 'b', vpc = net, zone = 'US-EAST-04A', version = 'v1.38', pod_cidr_name = '0', service_cidr_name = '1', internal_lb_cidr_names = ['2'], shared_storage_cluster = first)");
}

test "a bucket" {
    const name_rule = " is not a bucket name: 3 to 63 lowercase letters, digits and hyphens, with a letter or a digit at each end";
    const start = "coreweave.object_storage_bucket(name = 'files', zone = 'US-EAST-04A', tags = ";
    try expect_failures(&.{
        .{ "coreweave.object_storage_bucket(name = 'a.b', zone = 'US-EAST-04A')", bucket_message ++ "name: \"a.b\"" ++ name_rule },
        .{ "coreweave.object_storage_bucket(name = 'cw-files', zone = 'US-EAST-04A')", bucket_message ++ "name: CoreWeave reserves names such as \"cw-files\"" },
        .{ "coreweave.object_storage_bucket(name = 'files', zone = 'US-EAST-05A')", bucket_message ++ "zone: US-EAST-05A is not a zone that castor knows to have AI Object Storage, such as US-EAST-04A" },
        .{ start ++ "{str(i): '' for i in range(11)})", bucket_message ++ "tags: 11 tags are more than 10" },
        .{ start ++ "{'': 'x'})", bucket_message ++ "tags: a key is empty" },
        .{ start ++ "{'a\\n': 'x'})", bucket_message ++ "tags: a key has a control character, or is not UTF-8" },
        .{ start ++ "{'a': 'x\\n'})", bucket_message ++ "tags: the value of a has a control character, or is not UTF-8" },
        .{ "[coreweave.object_storage_bucket(name = 'files', zone = zone) for zone in ['US-EAST-04A', 'US-EAST-04B']]", "coreweave.object_storage_bucket: a.star:22:33 already declares one with the same name" },
        .{ bucket ++ "[coreweave.object_storage_bucket_versioning(bucket = files, status = status) for status in ['Enabled', 'Suspended']]", "coreweave.object_storage_bucket_versioning: a.star:23:44 already declares one with the same bucket" },
    });
    // AWS keeps these keys for itself, and CoreWeave does not.
    try expect_success(start ++ "{'aws:' + str(i): '' for i in range(10)})");
}

test "the rules of a lifecycle configuration" {
    const expire = "expiration = ObjectStorageLifecycleExpiration(days = 1)";
    const rule = "ObjectStorageLifecycleRule(id = 'a', status = 'Enabled', filter = ObjectStorageLifecycleFilter(), " ++ expire ++ ")";
    try expect_failures(&.{
        .{ lifecycle(""), lifecycle_message ++ "rule: the configuration needs a rule" },
        .{ lifecycle_rule(""), lifecycle_message ++ "rule[0]: the rule needs expiration, noncurrent_version_expiration or abort_incomplete_multipart_upload" },
        .{ lifecycle_rule(expire ++ ", id = '" ++ "a" ** 256 ++ "'"), lifecycle_message ++ "rule[0].id: the text has 256 characters, and the limit is 255" },
        .{ lifecycle(rule ++ ", " ++ rule), lifecycle_message ++ "rule[1].id: the list has \"a\" already" },
        .{ bucket ++ "coreweave.object_storage_bucket_lifecycle_configuration(bucket = files, rule = [ObjectStorageLifecycleRule(status = 'Enabled', filter = ObjectStorageLifecycleFilter(), " ++ expire ++ ") for i in range(1001)])", lifecycle_message ++ "rule: 1001 elements are more than 1000" },
        .{ lifecycle_rule("expiration = ObjectStorageLifecycleExpiration()"), lifecycle_message ++ "rule[0].expiration: it needs days, date or expired_object_delete_marker" },
        .{ lifecycle_rule("expiration = ObjectStorageLifecycleExpiration(days = 1, expired_object_delete_marker = True)"), lifecycle_message ++ "rule[0].expiration.expired_object_delete_marker: it cannot stand beside days or date" },
        .{ lifecycle_rule("expiration = ObjectStorageLifecycleExpiration(date = '2027-01-01')"), lifecycle_message ++ "rule[0].expiration.date: \"2027-01-01\" is not a time in UTC such as 2027-01-01T00:00:00Z" },
        .{ lifecycle(rule) ++ "\ncoreweave.object_storage_bucket_lifecycle_configuration(bucket = files, rule = [" ++ rule ++ "])", "coreweave.object_storage_bucket_lifecycle_configuration: a.star:23:56 already declares one with the same bucket" },
    });
    try expect_success(lifecycle_rule("expiration = ObjectStorageLifecycleExpiration(expired_object_delete_marker = True), id = '" ++ "a" ** 255 ++ "'"));
    try expect_success(lifecycle_rule("noncurrent_version_expiration = ObjectStorageNoncurrentVersionExpiration(noncurrent_days = 7, newer_noncurrent_versions = 2)"));
    try expect_success(lifecycle_rule("abort_incomplete_multipart_upload = ObjectStorageAbortIncompleteMultipartUpload(days_after_initiation = 7)"));
}

test "the filter of a lifecycle rule" {
    try expect_failures(&.{
        .{ lifecycle("ObjectStorageLifecycleRule(status = 'Enabled')"), "ObjectStorageLifecycleRule: missing argument for filter" },
        .{ lifecycle_filter("prefix = ''"), lifecycle_message ++ "rule[0].filter.prefix: an empty text matches every object. Leave prefix out if you want that" },
        .{ lifecycle_filter("tags = {'': 'x'}"), lifecycle_message ++ "rule[0].filter.tags: a key is empty" },
        .{ lifecycle_filter("object_size_greater_than = 5, object_size_less_than = 6"), lifecycle_message ++ "rule[0].filter.object_size_less_than: no size is greater than 5 and less than 6" },
        .{ lifecycle_filter("object_size_greater_than = 5, object_size_less_than = 1"), lifecycle_message ++ "rule[0].filter.object_size_less_than: no size is greater than 5 and less than 1" },
    });
    try expect_success(lifecycle_filter("prefix = 'logs/', tags = {'a': ''}, object_size_greater_than = 5000000000, object_size_less_than = 5000000002"));
}

test "the statements of a bucket policy" {
    try expect_failures(&.{
        .{ policy(""), policy_message ++ "statement: the policy needs a statement" },
        .{ allow(user ++ "action = [], resource = ['arn:aws:s3:::files']"), policy_message ++ "statement[0].action: the statement needs an action" },
        .{ allow(user ++ "action = ['s3:*'], resource = []"), policy_message ++ "statement[0].resource: the statement needs a resource" },
        .{ allow(user ++ "action = ['cwobject:*'], resource = ['arn:aws:s3:::files']"), policy_message ++ "statement[0].action: \"cwobject:*\" is not an action such as s3:GetObject" },
        .{ allow(user ++ "action = ['s3:*'], resource = ['files']"), policy_message ++ "statement[0].resource: \"files\" is not an ARN such as arn:aws:s3:::files/*" },
        .{ allow(user ++ read ++ "sid = ''"), policy_message ++ "statement[0].sid: \"\" is not a text with one or more characters, and none of them a control character" },
        .{ policy("BucketPolicyStatement(sid = 'a', effect = 'Allow', " ++ user ++ read ++ ") for i in range(2)"), policy_message ++ "statement[1].sid: the list has \"a\" already" },
        .{ allow(user ++ "action = ['s3:*'], resource = ['arn:aws:s3:::" ++ "a" ** 20_480 ++ "']"), policy_message ++ "statement: the JSON has 20635 bytes, and the limit is 20480" },
        .{ allow(user ++ read) ++ "\ncoreweave.object_storage_bucket_policy(bucket = files, statement = [BucketPolicyStatement(effect = 'Deny', " ++ everyone ++ read ++ ")])", "coreweave.object_storage_bucket_policy: a.star:23:39 already declares one with the same bucket" },
    });
    try expect_success(allow(user ++ "action = ['s3:*'], resource = ['arn:aws:s3:::" ++ "a" ** 20_325 ++ "']"));
}

test "the principals of a bucket policy" {
    const form = " is not \"*\" or an ARN such as arn:aws:iam::<organization>:coreweave/<user>";
    try expect_failures(&.{
        .{ allow("principal = {}, " ++ read), policy_message ++ "statement[0].principal: the statement needs a principal" },
        .{ allow("principal = {'Service': ['*']}, " ++ read), policy_message ++ "statement[0].principal: \"Service\" is not a type of principal: CW or AWS" },
        .{ allow("principal = {'CW': []}, " ++ read), policy_message ++ "statement[0].principal: the list of CW is empty" },
        .{ allow("principal = {'CW': ['arn:aws:iam::a1:user/u']}, " ++ read), policy_message ++ "statement[0].principal: \"arn:aws:iam::a1:user/u\"" ++ form },
        .{ allow(everyone ++ read), policy_message ++ "statement[0].condition: the principal \"*\" is everyone on the internet. Limit it with a condition, such as {\"StringEquals\": {\"cw:PrincipalOrgID\": [...]}}" },
    });
    try expect_success(allow(everyone ++ read ++ "condition = {'StringEquals': {'cw:PrincipalOrgID': ['a1']}}"));
    try expect_success(policy("BucketPolicyStatement(effect = 'Deny', " ++ everyone ++ read ++ ")"));
}

test "the conditions of a bucket policy" {
    try expect_failures(&.{
        .{ allow(user ++ read ++ "condition = {'DateLessThan': {'a': ['b']}}"), policy_message ++ "statement[0].condition: \"DateLessThan\" is not an operator of CoreWeave, such as StringEquals" },
        .{ allow(user ++ read ++ "condition = {'Null': {}}"), policy_message ++ "statement[0].condition: Null has no condition key" },
        .{ allow(user ++ read ++ "condition = {'Null': {'': ['true']}}"), policy_message ++ "statement[0].condition: a condition key of Null is empty, has a control character, or is not UTF-8" },
        .{ allow(user ++ read ++ "condition = {'Null': {'s3:if-match': []}}"), policy_message ++ "statement[0].condition: Null has no value for s3:if-match" },
        .{ allow(user ++ read ++ "condition = {'Null': {'s3:if-match': ['a\\n']}}"), policy_message ++ "statement[0].condition: a value of s3:if-match has a control character, or is not UTF-8" },
    });
    try expect_success(allow(user ++ read ++ "condition = {'ForAnyValue:StringEquals': {'iam:a1:groups': ['a', 'b']}}"));
}

test "a zone that castor does not know, and a resource of the other provider" {
    try expect_failure("coreweave.object_storage_bucket(name = 'files', zone = 'US-EAST-4A')", "\"US-EAST-4A\" is not a AvailabilityZone (did you mean \"US-EAST-04A\"?)");
    try expect_failure("coreweave.cks_cluster(vpc = vpc, " ++ cluster_base ++ cluster_prefixes ++ ")", "coreweave.cks_cluster: for parameter vpc: got Vpc, want NetworkingVpc");
}
