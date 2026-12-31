//! Mistakes with application load balancers, secure listeners and the rules of a listener. configuration_test.zig has
//! most of those with network load balancers.
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

/// Makes `web`, an application load balancer, `flows`, a network load balancer, and target groups for both.
const balancers =
    \\second = aws_subnet(name = "b", vpc = vpc, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1b")
    \\both = [SubnetMapping(subnet = subnet), SubnetMapping(subnet = second)]
    \\web = aws_load_balancer(name = "web", type = "application", scheme = "internal", subnet_mappings = both, security_groups = [group])
    \\flows = aws_load_balancer(name = "flows", type = "network", scheme = "internal", subnet_mappings = both, security_groups = [group])
    \\pages = aws_target_group(name = "pages", vpc = vpc, protocol = "HTTP", port = 80)
    \\calls = aws_target_group(name = "calls", vpc = vpc, protocol = "HTTPS", protocol_version = "GRPC", port = 443)
    \\plain = aws_target_group(name = "plain", vpc = vpc, protocol = "TCP", port = 80)
    \\sealed = aws_target_group(name = "sealed", vpc = vpc, protocol = "TLS", port = 443)
    \\certificate = "arn:aws:acm:us-east-1:222222222222:certificate/12345678-1234-1234-1234-123456789012"
    \\
;
const listener = balancers ++ "listener = aws_listener(load_balancer = web, port = 80, protocol = 'HTTP', target_group = pages)\n";
const one_action = "the call needs exactly one of target_group, redirect_config and fixed_response_config";

inline fn balancer(comptime arguments: []const u8) []const u8 {
    return balancers ++ "aws_load_balancer(name = 'x', type = 'application', security_groups = [group], " ++ arguments ++ ")\n";
}

inline fn group(comptime arguments: []const u8) []const u8 {
    return "aws_target_group(name = 'x', vpc = vpc, port = 80, " ++ arguments ++ ")\n";
}

inline fn http(comptime arguments: []const u8) []const u8 {
    return balancers ++ "aws_listener(load_balancer = web, port = 80, protocol = 'HTTP', " ++ arguments ++ ")\n";
}

inline fn https(comptime arguments: []const u8) []const u8 {
    return balancers ++ "aws_listener(load_balancer = web, port = 443, protocol = 'HTTPS', " ++ arguments ++ ")\n";
}

inline fn network(comptime arguments: []const u8) []const u8 {
    return balancers ++ "aws_listener(load_balancer = flows, port = 443, " ++ arguments ++ ")\n";
}

inline fn redirect(comptime arguments: []const u8) []const u8 {
    return http("redirect_config = RedirectConfig(status_code = 'HTTP_301', " ++ arguments ++ ")");
}

inline fn response(comptime arguments: []const u8) []const u8 {
    return http("fixed_response_config = FixedResponseConfig(" ++ arguments ++ ")");
}

inline fn rule(comptime conditions: []const u8) []const u8 {
    return listener ++ "aws_listener_rule(listener = listener, priority = 1, target_group = pages, conditions = [" ++ conditions ++ "])\n";
}

inline fn condition(comptime field: []const u8, comptime rest: []const u8) []const u8 {
    return "RuleCondition(field = '" ++ field ++ "', " ++ rest ++ ")";
}

/// A network load balancer with a second subnet in the zone.
inline fn in_oregon(comptime zone: []const u8) []const u8 {
    return
    \\oregon = aws_vpc(name = "o", region = aws_region(account = production, name = "us-west-2"), cidr_block = "10.0.0.0/16")
    \\first = aws_subnet(name = "a", vpc = oregon, cidr_block = "10.0.0.0/24", availability_zone = "us-west-2a")
    \\guard = aws_security_group(name = "o", vpc = oregon, description = "o", ingress = [], egress = [])
    \\
    ++ "other = aws_subnet(name = 'b', vpc = oregon, cidr_block = '10.0.1.0/24', availability_zone = '" ++ zone ++ "')\n" ++
        "aws_load_balancer(name = 'o', type = 'network', scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = first), SubnetMapping(subnet = other)], security_groups = [guard])\n";
}

test "application load balancers" {
    const public = "scheme = 'internet-facing', ";
    try expect_success(balancer(public ++ "subnet_mappings = both"));
    // A local zone is enough by itself, and it has no smallest block.
    try expect_success(balancer("scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = aws_subnet(name = 'c', vpc = vpc, cidr_block = '10.0.2.0/28', availability_zone = 'us-east-1-bos-1a'))]"));
    try expect_success(balancer("scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = subnet), SubnetMapping(subnet = aws_subnet(name = 'c', vpc = vpc, cidr_block = '10.0.2.0/27', availability_zone = 'us-east-1c'))]"));
    try expect_failures(&.{
        .{ balancer(public ++ "subnet_mappings = [SubnetMapping(subnet = subnet)]"), "aws_load_balancer: for parameter subnet_mappings: an application load balancer needs subnets in 2 availability zones or more" },
        .{ balancer(public ++ "subnet_mappings = [SubnetMapping(subnet = subnet), SubnetMapping(subnet = second, eip = aws_eip(name = 'x', region = virginia))]"), "aws_load_balancer: for parameter subnet_mappings[1].eip: only a network load balancer takes one" },
        .{ balancer("scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = subnet), SubnetMapping(subnet = aws_subnet(name = 'c', vpc = vpc, cidr_block = '10.0.2.0/28', availability_zone = 'us-east-1c'))]"), "aws_load_balancer: for parameter subnet_mappings[1].subnet: c has the block 10.0.2.0/28, and an application load balancer needs /27 or a larger one" },
        .{ balancer("scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = subnet), SubnetMapping(subnet = aws_subnet(name = 'c', vpc = vpc, cidr_block = '10.0.2.0/24', availability_zone = 'us-east-1-bos-1a'))]"), "aws_load_balancer: for parameter subnet_mappings[1].subnet: a is in us-east-1a and c in us-east-1-bos-1a, and the zones of an application load balancer must have one type: availability zones, local zones or Wavelength zones" },
        .{ balancer("scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = aws_subnet(name = 'c', vpc = vpc, cidr_block = '10.0.2.0/24', availability_zone = 'us-east-1-bos-1a')), SubnetMapping(subnet = subnet)]"), "aws_load_balancer: for parameter subnet_mappings[1].subnet: c is in us-east-1-bos-1a and a in us-east-1a, and the zones of an application load balancer must have one type: availability zones, local zones or Wavelength zones" },
        .{ balancer("scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = aws_subnet(name = 'c', vpc = vpc, cidr_block = '10.0.2.0/24', availability_zone = 'us-east-1-bos-1a')), SubnetMapping(subnet = aws_subnet(name = 'd', vpc = vpc, cidr_block = '10.0.3.0/24', availability_zone = 'us-east-1-wl1-bos-wlz-1'))]"), "aws_load_balancer: for parameter subnet_mappings[1].subnet: c is in us-east-1-bos-1a and d in us-east-1-wl1-bos-wlz-1, and the zones of an application load balancer must have one type: availability zones, local zones or Wavelength zones" },
        .{ balancers ++ "aws_vpc_endpoint_service(name = 'x', network_load_balancers = [flows, web])", "aws_vpc_endpoint_service: for parameter network_load_balancers[1]: web is an application load balancer, and an endpoint service takes only network load balancers" },
    });
}

test "the zones of a network load balancer" {
    inline for (.{ "us-west-2b", "us-west-2-phx-2a" }) |zone| try expect_success(in_oregon(zone));
    inline for (.{ "us-west-2-lax-1a", "us-west-2-wl1-sea-wlz-1" }) |zone| try expect_failures(&.{
        .{ in_oregon(zone), "aws_load_balancer: for parameter subnet_mappings[1].subnet: b is in " ++ zone ++ ", and a network load balancer takes only availability zones and the local zone us-west-2-phx-2a" },
    });
}

test "target groups for HTTP and TLS" {
    try expect_success(group("protocol = 'HTTP', protocol_version = 'HTTP2', health_check_protocol = 'HTTPS', matcher = '200-299,404'"));
    try expect_success(group("protocol = 'HTTPS', protocol_version = 'GRPC', health_check_path = '/shop.Health/Check', matcher = '0,12'"));
    try expect_success(group("protocol = 'TLS', health_check_protocol = 'HTTP', matcher = '200-599'"));
    // The default timeout of these groups is 5 seconds.
    try expect_success(group("protocol = 'HTTP', health_check_interval_seconds = 6"));
    try expect_success(group("protocol = 'HTTP', health_check_interval_seconds = 5, health_check_timeout_seconds = 4"));
    try expect_success(group("protocol = 'TLS', health_check_interval_seconds = 10, health_check_timeout_seconds = 10"));
    const not_http = "it needs health_check_protocol = \"HTTP\" or \"HTTPS\"";
    try expect_failures(&.{
        .{ group("protocol = 'TCP', protocol_version = 'HTTP2'"), "aws_target_group: for parameter protocol_version: it needs protocol = \"HTTP\" or \"HTTPS\"" },
        .{ group("protocol = 'HTTP', health_check_protocol = 'TCP'"), "aws_target_group: for parameter health_check_protocol: a target group with the protocol HTTP takes HTTP or HTTPS" },
        .{ group("protocol = 'TLS', matcher = '200'"), "aws_target_group: for parameter matcher: " ++ not_http },
        .{ group("protocol = 'TLS', health_check_path = '/'"), "aws_target_group: for parameter health_check_path: " ++ not_http },
        .{ group("protocol = 'HTTP', matcher = '200" ++ ",200" ** 64 ++ "'"), "aws_target_group: for parameter matcher: the text has 259 characters, and the limit is 256" },
        .{ group("protocol = 'HTTP', health_check_interval_seconds = 5"), "aws_target_group: missing argument for health_check_timeout_seconds, which an interval of 5 seconds needs" },
        .{ group("protocol = 'HTTPS', health_check_interval_seconds = 10, health_check_timeout_seconds = 10"), "aws_target_group: for parameter health_check_timeout_seconds: 10 is also health_check_interval_seconds, and a target group with the protocol HTTPS needs a longer interval" },
        .{ group("protocol = 'HTTP', matcher = '200-500'"), "aws_target_group: for parameter matcher: \"200-500\" is not a list of codes from 200 to 499, such as 200 or 200-499" },
        .{ group("protocol = 'HTTP', protocol_version = 'GRPC', matcher = '200'"), "aws_target_group: for parameter matcher: \"200\" is not a list of codes from 0 to 99, such as 0 or 0-99" },
        .{ group("protocol = 'TCP', health_check_protocol = 'HTTP', matcher = '600'"), "aws_target_group: for parameter matcher: \"600\" is not a list of codes from 200 to 599, such as 200 or 200-599" },
    });
}

test "listeners" {
    try expect_success(https("certificate_arn = certificate, target_group = calls"));
    try expect_success(https("certificate_arn = 'arn:aws:iam::222222222222:server-certificate/web', ssl_policy = 'ELBSecurityPolicy-TLS13-1-3-2021-06', target_group = pages"));
    try expect_success(network("protocol = 'TLS', certificate_arn = certificate, target_group = plain"));
    try expect_success(network("protocol = 'TLS', certificate_arn = certificate, target_group = sealed"));
    try expect_failures(&.{
        .{ http(""), "aws_listener: " ++ one_action },
        .{ http("target_group = pages, fixed_response_config = FixedResponseConfig(status_code = '404')"), "aws_listener: " ++ one_action },
        .{ network("protocol = 'TCP'"), "aws_listener: missing argument for target_group" },
        .{ network("protocol = 'TCP', redirect_config = RedirectConfig(status_code = 'HTTP_301', port = '80')"), "aws_listener: for parameter redirect_config: it needs an application load balancer, and flows is a network load balancer" },
        .{ network("protocol = 'TCP', target_group = plain, fixed_response_config = FixedResponseConfig(status_code = '404')"), "aws_listener: for parameter fixed_response_config: it needs an application load balancer, and flows is a network load balancer" },
        .{ network("protocol = 'HTTPS', target_group = pages"), "aws_listener: for parameter protocol: flows is a network load balancer, which takes TCP, UDP, TCP_UDP or TLS" },
        .{ balancers ++ "aws_listener(load_balancer = web, port = 80, protocol = 'TCP', target_group = plain)", "aws_listener: for parameter protocol: web is an application load balancer, which takes HTTP or HTTPS" },
        .{ http("target_group = plain"), "aws_listener: for parameter target_group: plain takes TCP, and not HTTP" },
        .{ network("protocol = 'TCP', target_group = sealed"), "aws_listener: for parameter target_group: sealed takes TLS, and not TCP" },
        .{ http("target_group = calls"), "aws_listener: for parameter target_group: calls has protocol_version = \"GRPC\", which needs a listener with the protocol HTTPS" },
        .{ https("target_group = pages"), "aws_listener: missing argument for certificate_arn, which protocol = \"HTTPS\" needs" },
        .{ http("target_group = pages, certificate_arn = certificate"), "aws_listener: for parameter certificate_arn: it needs protocol = \"HTTPS\" or \"TLS\"" },
        .{ http("target_group = pages, ssl_policy = 'ELBSecurityPolicy-2016-08'"), "aws_listener: for parameter ssl_policy: it needs protocol = \"HTTPS\" or \"TLS\"" },
        .{ https("target_group = pages, certificate_arn = 'web'"), "aws_listener: for parameter certificate_arn: \"web\" is not the ARN of a certificate of ACM or IAM, such as arn:aws:acm:us-east-1:111122223333:certificate/12345678-1234-1234-1234-123456789012" },
        .{ https("target_group = pages, certificate_arn = 'arn:aws:acm:eu-west-1:222222222222:certificate/a'"), "aws_listener: for parameter certificate_arn: the certificate is in eu-west-1, and not in us-east-1" },
        .{ https("target_group = pages, certificate_arn = certificate, ssl_policy = 'TLS13'"), "aws_listener: for parameter ssl_policy: \"TLS13\" is not a security policy such as ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09" },
    });
}

test "redirects and fixed responses" {
    try expect_success(redirect("protocol = 'HTTPS', port = '443'"));
    try expect_success(redirect("host = 'www.example.com', path = '/new/#{path}', query = ''"));
    try expect_success(redirect("path = '/#{host}/#{port}', query = 'from=#{protocol}&#{query}'"));
    try expect_success(redirect("port = '#{port}', protocol = '#{protocol}', path = '/a'"));
    try expect_success(response("status_code = '503', content_type = 'text/html', message_body = '<p>\\n' + 'é' * 1019"));
    const same = "aws_listener: for parameter redirect_config: it leads back to the same address, so it must change the protocol, the host, the port or the path";
    try expect_failures(&.{
        .{ redirect("port = '0'"), "aws_listener: for parameter redirect_config.port: \"0\" is not a port from 1 to 65535, or #{port}" },
        .{ redirect("port = '65536'"), "aws_listener: for parameter redirect_config.port: \"65536\" is not a port from 1 to 65535, or #{port}" },
        .{ redirect("path = 'new'"), "aws_listener: for parameter redirect_config.path: \"new\" does not start with /" },
        .{ redirect("path = '/a b'"), "aws_listener: for parameter redirect_config.path: \"/a b\" can have only ASCII characters, without spaces" },
        .{ redirect("path = '/' * 129"), "aws_listener: for parameter redirect_config.path: the text has 129 characters, and the limit is 128" },
        .{ redirect("path = '/#{query}'"), "aws_listener: for parameter redirect_config.path: AWS does not replace #{query} there" },
        .{ redirect("host = '#{host'"), "aws_listener: for parameter redirect_config.host: \"#{host\" has a #{ without its }" },
        .{ redirect("host = ''"), "aws_listener: for parameter redirect_config.host: the text is empty" },
        .{ redirect("query = 'a=1'"), same },
        .{ redirect("protocol = 'HTTP', host = '#{host}', port = '80', path = '/#{path}'"), same },
        .{ https("certificate_arn = certificate, redirect_config = RedirectConfig(status_code = 'HTTP_302', protocol = 'HTTP')"), "aws_listener: for parameter redirect_config.protocol: AWS does not redirect HTTPS to HTTP" },
        .{ response("status_code = '301'"), "aws_listener: for parameter fixed_response_config.status_code: \"301\" is not a status such as 200, 404 or 503. For a 3XX status, use redirect_config" },
        .{ response("status_code = '404', message_body = '\u{e9}'[0:1]"), "aws_listener: for parameter fixed_response_config.message_body: the text is not UTF-8" },
        .{ response("status_code = '404', message_body = 'a' * 1025"), "aws_listener: for parameter fixed_response_config.message_body: the text has 1025 characters, and the limit is 1024" },
    });
}

test "listener rules" {
    const path = condition("path-pattern", "values = ['/api/*']");
    try expect_success(rule(path));
    try expect_success(rule(condition("http-header", "http_header_name = 'X-A', values = ['1']") ++ ", " ++ condition("http-header", "http_header_name = 'X-B', values = ['1']")));
    try expect_success(rule(condition("host-header", "values = ['a.com', 'b.com', '*.a.com']") ++ ", " ++ condition("path-pattern", "values = ['/?/*', '/**']")));
    // The listener and the rule can send to the same group.
    try expect_success(rule(condition("source-ip", "values = ['192.0.2.0/24', '2001:db8::/32']") ++ ", " ++ condition("http-request-method", "values = ['GET', 'HEAD']")));
    const elsewhere = balancers ++ "other = aws_load_balancer(name = 'other', type = 'application', scheme = 'internal', subnet_mappings = both, security_groups = [group])\n";
    try expect_failures(&.{
        .{ rule(""), "aws_listener_rule: for parameter conditions: the rule needs a condition" },
        .{ rule(condition("path-pattern", "values = []")), "aws_listener_rule: for parameter conditions[0].values: the condition needs a value" },
        .{ rule(condition("path-pattern", "values = ['/a', '/b', '/c', '/d']")), "aws_listener_rule: for parameter conditions[0].values: 4 values are more than 3" },
        .{ rule(path ++ ", " ++ path), "aws_listener_rule: for parameter conditions[1].field: the rule has a condition for \"path-pattern\" already" },
        .{ rule(condition("path-pattern", "values = ['/a', '/b', '/c']") ++ ", " ++ condition("source-ip", "values = ['10.0.0.0/8', '192.0.2.0/24', '198.51.100.0/24']")), "aws_listener_rule: for parameter conditions: the rule has 6 values, and the limit is 5" },
        .{ rule(condition("path-pattern", "values = ['/*/*/*', '/?/?/?']")), "aws_listener_rule: for parameter conditions: the rule has 6 wildcards, and the limit is 5" },
        .{ rule(condition("path-pattern", "values = ['/a'], http_header_name = 'X-A'")), "aws_listener_rule: for parameter conditions[0].http_header_name: only the field \"http-header\" takes it" },
        .{ rule(condition("http-header", "values = ['a']")), "aws_listener_rule: for parameter conditions[0]: missing argument for http_header_name, which the field \"http-header\" needs" },
        .{ rule(condition("http-header", "values = ['a'], http_header_name = 'Host'")), "aws_listener_rule: for parameter conditions[0].http_header_name: \"Host\" is not the name of a header such as User-Agent. For the header Host, use the field \"host-header\"" },
        .{ rule(condition("http-header", "values = [''], http_header_name = 'X-A'")), "aws_listener_rule: for parameter conditions[0].values: \"\" is not a text of 1 to 128 visible ASCII characters" },
        .{ rule(condition("host-header", "values = ['localhost']")), "aws_listener_rule: for parameter conditions[0].values: \"localhost\" is not a host such as *.example.com" },
        .{ rule(condition("path-pattern", "values = ['api/*']")), "aws_listener_rule: for parameter conditions[0].values: \"api/*\" is not a path such as /images/*" },
        .{ rule(condition("http-request-method", "values = ['get']")), "aws_listener_rule: for parameter conditions[0].values: \"get\" is not a method in capital letters, such as GET" },
        .{ rule(condition("source-ip", "values = ['192.0.2.1']")), "aws_listener_rule: for parameter conditions[0].values: \"192.0.2.1\" is not a CIDR block of sources, such as 192.0.2.0/24 or 2001:db8::/32" },
        .{ listener ++ "aws_listener_rule(listener = listener, priority = 0, target_group = pages, conditions = [" ++ path ++ "])", "aws_listener_rule: for parameter priority: 0 is not between 1 and 50000" },
        .{ listener ++ "aws_listener_rule(listener = listener, priority = 50001, target_group = pages, conditions = [" ++ path ++ "])", "aws_listener_rule: for parameter priority: 50001 is not between 1 and 50000" },
        .{ listener ++ "[aws_listener_rule(listener = listener, priority = 1, target_group = pages, conditions = [" ++ path ++ "]) for i in range(2)]", "aws_listener_rule: a.star:32:19 already declares one with the same listener and priority" },
        .{ listener ++ "aws_listener_rule(listener = listener, priority = 1, conditions = [" ++ path ++ "])", "aws_listener_rule: " ++ one_action },
        .{ balancers ++ "aws_listener_rule(listener = aws_listener(load_balancer = flows, port = 80, protocol = 'TCP', target_group = plain), priority = 1, target_group = plain, conditions = [" ++ path ++ "])", "aws_listener_rule: for parameter listener: flows is a network load balancer, and castor offers rules only for an application load balancer" },
        // The group of a rule belongs to the load balancer of its listener.
        .{ elsewhere ++ "first = aws_listener(load_balancer = web, port = 80, protocol = 'HTTP', fixed_response_config = FixedResponseConfig(status_code = '404'))\naws_listener_rule(listener = first, priority = 1, target_group = pages, conditions = [" ++ path ++ "])\naws_listener(load_balancer = other, port = 80, protocol = 'HTTP', target_group = pages)", "aws_listener: for parameter target_group: pages belongs to the load balancer web already" },
    });
}
