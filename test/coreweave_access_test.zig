//! The message for each mistake in what gives access to CoreWeave and its storage, and what is right at the edge of a rule.
const std = @import("std");
const support = @import("mistake_support.zig");

const expect_failure = support.expect_failure;
const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const settings_message = "coreweave_object_storage_bucket_settings: for parameter ";
const inventory_message = "coreweave_object_storage_bucket_inventory: for parameter ";
const key_message = "coreweave_object_storage_access_key: for parameter ";
const organization_message = "coreweave_object_storage_organization_access_policy: for parameter ";
const account_message = "coreweave_iam_service_account: for parameter ";
const access_message = "coreweave_iam_access_policy: for parameter ";
const oidc_message = "coreweave_workload_federation_oidc_config: for parameter ";
const trust_message = "coreweave_iam_service_account_oidc_trust_config: for parameter ";
const namespace_message = "coreweave_container_registry_namespace: for parameter ";
const registry_message = "coreweave_container_registry_access_configuration: for parameter ";
const cleanup_message = "coreweave_container_registry_lifecycle_policy: for parameter ";

const not_text = " is not a text with one or more characters, and none of them a control character";
const not_id = " is not an ID: 1 to 63 lowercase letters, digits and hyphens, with a letter at the start and no hyphen at the end";

const bucket = "files = coreweave_object_storage_bucket(name = 'files', zone = 'US-EAST-04A')\n";

/// The same call, without the name for its value. A file cannot give a name twice.
inline fn unnamed(comptime call: []const u8) []const u8 {
    return comptime call[std.mem.find(u8, call, " = ").? + 3 ..];
}

inline fn settings(comptime arguments: []const u8) []const u8 {
    return bucket ++ "coreweave_object_storage_bucket_settings(bucket = files, " ++ arguments ++ ")";
}

const inventory_base = "bucket = files, included_object_versions = 'All', frequency = 'Daily', ";
const destination = "destination = ObjectStorageInventoryDestination(bucket = files, format = 'CSV'), ";

inline fn inventory(comptime arguments: []const u8) []const u8 {
    return bucket ++ "coreweave_object_storage_bucket_inventory(" ++ inventory_base ++ arguments ++ ")";
}

inline fn access_key(comptime attributes: []const u8) []const u8 {
    return "coreweave_object_storage_access_key(name = 'a', duration_seconds = 0, attributes = " ++ attributes ++ ")";
}

inline fn organization_policy(comptime statements: []const u8) []const u8 {
    return "coreweave_object_storage_organization_access_policy(name = 'a', statements = [" ++ statements ++ "])";
}

inline fn statement(comptime actions: []const u8, comptime resources: []const u8, comptime principals: []const u8) []const u8 {
    return "OrganizationAccessPolicyStatement(name = 'a', effect = 'Allow', actions = " ++ actions ++ ", resources = " ++ resources ++ ", principals = " ++ principals ++ ")";
}

const account = "ci = coreweave_iam_service_account(id = 'ci', organization_id = 'a1b2c3')\n";

inline fn access_policy(comptime rules: []const u8) []const u8 {
    return account ++ "coreweave_iam_access_policy(access_policy_id = 'a', organization_id = 'a1b2c3', rules = " ++ rules ++ ")";
}

inline fn access_rule(comptime arguments: []const u8) []const u8 {
    return access_policy("[IamAccessPolicyRule(" ++ arguments ++ ")]");
}

inline fn oidc_config(comptime arguments: []const u8) []const u8 {
    return "idp = coreweave_workload_federation_oidc_config(" ++ arguments ++ ")\n";
}

const good_oidc_config = oidc_config("name = 'github', issuer_url = 'https://issuer.example.com', audience = 'castor'");

inline fn trust(comptime arguments: []const u8) []const u8 {
    return account ++ good_oidc_config ++ "coreweave_iam_service_account_oidc_trust_config(service_account = ci, workload_federation_oidc_config = idp, " ++ arguments ++ ")";
}

const namespace = "images = coreweave_container_registry_namespace(name = 'images', zone = 'US-EAST-04A')\n";

inline fn registry_access(comptime arguments: []const u8) []const u8 {
    return namespace ++ "coreweave_container_registry_access_configuration(namespace = images, " ++ arguments ++ ")";
}

inline fn registry_networks(comptime arguments: []const u8) []const u8 {
    return registry_access("policy_sets = {}, request_ip_acl = ContainerRegistryRequestIpAcl(" ++ arguments ++ ")");
}

/// Policy sets with this many rules in total.
inline fn policy_sets(comptime count: []const u8) []const u8 {
    return "policy_sets = {'a': ContainerRegistryPolicySet(identity_selector = 'COREWEAVE', rules = {str(i): ContainerRegistryPolicyRule(expression = 'true') for i in range(" ++ count ++ ")})}";
}

inline fn cleanup(comptime rules: []const u8) []const u8 {
    return namespace ++ "coreweave_container_registry_lifecycle_policy(namespace = images, rules = " ++ rules ++ ")";
}

test "the settings of a bucket" {
    try expect_failures(&.{
        .{ settings("archive_enabled = True"), settings_message ++ "archive_enabled: it needs archive_after_last_access_days" },
        .{ settings("archive_after_last_access_days = 60"), settings_message ++ "archive_after_last_access_days: it needs archive_enabled = True" },
        .{ settings("archive_enabled = False, archive_after_last_access_days = 60"), settings_message ++ "archive_after_last_access_days: it needs archive_enabled = True" },
        .{ settings("archive_enabled = True, archive_after_last_access_days = 0"), settings_message ++ "archive_after_last_access_days: 0 is not between 1 and 4294967295" },
        .{ settings("") ++ "\ncoreweave_object_storage_bucket_settings(bucket = files)", "coreweave_object_storage_bucket_settings: a.star:23:41 already declares one with the same bucket" },
    });
    try expect_success(settings("audit_logging_enabled = True, capacity_cap_bytes = 0, archive_enabled = True, archive_after_last_access_days = 1, metadata_table_enabled = False"));
    try expect_success(settings("capacity_cap_bytes = 5000000000000, archive_enabled = False"));
}

test "the inventory of a bucket" {
    try expect_failures(&.{
        .{ inventory("name = '', " ++ destination), inventory_message ++ "name: \"\"" ++ not_text },
        .{ inventory("name = 'a', prefix = '', " ++ destination), inventory_message ++ "prefix: \"\"" ++ not_text },
        .{ inventory("name = 'a', destination = ObjectStorageInventoryDestination(bucket = files, format = 'CSV', prefix = '')"), inventory_message ++ "destination.prefix: \"\"" ++ not_text },
        .{ inventory("name = 'a', optional_fields = ['Size', 'ETag', 'Size'], " ++ destination), inventory_message ++ "optional_fields: the list has Size twice" },
        .{ inventory("name = 'a', " ++ destination) ++ "\ncoreweave_object_storage_bucket_inventory(name = 'a', " ++ inventory_base ++ destination ++ ")", "coreweave_object_storage_bucket_inventory: a.star:23:42 already declares one with the same bucket and name" },
        .{ bucket ++ "[coreweave_object_storage_bucket_inventory(name = str(i), " ++ inventory_base ++ destination ++ ") for i in range(1001)]", inventory_message ++ "bucket: 1001 inventories are more than 1000" },
    });
    try expect_success(bucket ++ "[coreweave_object_storage_bucket_inventory(name = str(i), " ++ inventory_base ++ destination ++ ") for i in range(1000)]");
}

test "the name and the attributes of an access key" {
    const name_rule = " a name with 1 to 63 letters, digits, hyphens, underscores and dots, and a letter or a digit at each end";
    try expect_failures(&.{
        .{ "coreweave_object_storage_access_key(name = 'a', attributes = {})", "coreweave_object_storage_access_key: missing argument for duration_seconds" },
        .{ "coreweave_object_storage_access_key(name = 'a b', duration_seconds = 0)", key_message ++ "name: \"a b\" is not" ++ name_rule },
        .{ access_key("{str(i): '' for i in range(15)}"), key_message ++ "attributes: 15 attributes are more than 14" },
        .{ access_key("{'Team': 'a'}"), key_message ++ "attributes: \"Team\" is not the name of an attribute: 1 to 63 lowercase letters, digits and hyphens, with a letter or a digit at each end" },
        .{ access_key("{'cw-team': 'a'}"), key_message ++ "attributes: castor or CoreWeave keeps names such as \"cw-team\"" },
        .{ access_key("{'role-a': 'a'}"), key_message ++ "attributes: castor or CoreWeave keeps names such as \"role-a\"" },
        .{ access_key("{'groups': 'a'}"), key_message ++ "attributes: castor or CoreWeave keeps names such as \"groups\"" },
        .{ access_key("{'castor-name': 'a'}"), key_message ++ "attributes: castor or CoreWeave keeps names such as \"castor-name\"" },
        .{ access_key("{'team': '-a'}"), key_message ++ "attributes: the value of team is not empty and not" ++ name_rule },
        .{ access_key("{}") ++ "\n" ++ access_key("{}"), "coreweave_object_storage_access_key: a.star:22:36 already declares one with the same name" },
    });
    try expect_success("coreweave_object_storage_access_key(name = '" ++ "a" ** 63 ++ "', duration_seconds = 4294967295, attributes = {str(i): '' for i in range(14)})");
    try expect_success(access_key("{'team': 'A_1.b'}"));
}

test "the statements of an organization access policy" {
    const read = "['s3:GetObject']";
    try expect_failures(&.{
        .{ organization_policy(""), organization_message ++ "statements: the policy needs a statement" },
        .{ organization_policy(statement("[]", "['*']", "['*']")), organization_message ++ "statements[0].actions: the statement needs an action" },
        .{ organization_policy(statement(read, "[]", "['*']")), organization_message ++ "statements[0].resources: the statement needs a resource" },
        .{ organization_policy(statement(read, "['*']", "[]")), organization_message ++ "statements[0].principals: the statement needs a principal" },
        .{ organization_policy(statement("['GetObject']", "['*']", "['*']")), organization_message ++ "statements[0].actions: \"GetObject\" is not an action such as s3:GetObject or cwobject:CreateAccessKey" },
        .{ organization_policy(statement(read, "['arn:aws:s3:::files']", "['*']")), organization_message ++ "statements[0].resources: \"arn:aws:s3:::files\" is not the name of a bucket such as files, or files/* for its objects. An organization access policy takes no ARN" },
        .{ organization_policy(statement(read, "['*']", "['ann']")), organization_message ++ "statements[0].principals: \"ann\" is not \"*\", or a name such as coreweave/<user> or role/<name>. An organization access policy takes no ARN" },
        .{ organization_policy(statement("['cwobject:CreateAccessKey']", "['files']", "['*']")), organization_message ++ "statements[0].resources: cwobject:CreateAccessKey is not for one bucket, so it needs [\"*\"]" },
        .{ organization_policy(statement("['s3:GetObject', 's3:ListAllMyBuckets']", "['files']", "['*']")), organization_message ++ "statements[0].resources: s3:ListAllMyBuckets is not for one bucket, so it needs [\"*\"]" },
        .{ organization_policy(statement(read, "['*']", "['*']") ++ " for i in range(2)"), organization_message ++ "statements[1].name: the list has \"a\" already" },
        .{ "[" ++ organization_policy(statement(read, "['*']", "['*']")) ++ " for i in range(2)]", "coreweave_object_storage_organization_access_policy: a.star:22:53 already declares one with the same name" },
        .{ "[coreweave_object_storage_organization_access_policy(name = str(i), statements = [" ++ statement(read, "['*']", "['*']") ++ "]) for i in range(101)]", "coreweave_object_storage_organization_access_policy: an organization has 100 policies or fewer" },
    });
    try expect_success("[coreweave_object_storage_organization_access_policy(name = str(i), statements = [" ++ statement(read, "['*']", "['*']") ++ "]) for i in range(100)]");
    try expect_success(organization_policy(statement("['cwobject:*', 's3:*']", "['files', '*']", "['coreweave/u', 'role/Admin']")));
}

test "a service account" {
    try expect_failures(&.{
        .{ "coreweave_iam_service_account(id = 'CI', organization_id = 'a1b2c3')", account_message ++ "id: \"CI\"" ++ not_id },
        .{ "coreweave_iam_service_account(id = 'ci', organization_id = 'example')", account_message ++ "organization_id: \"example\" is not the ID of an organization: 6 lowercase letters and digits" },
        .{ "coreweave_iam_service_account(id = 'ci', organization_id = 'a1b2c3', display_name = '" ++ "a" ** 64 ++ "')", account_message ++ "display_name: the text has 64 characters, and the limit is 63" },
        .{ account ++ unnamed(account), "coreweave_iam_service_account: a.star:22:35 already declares one with the same id and organization_id" },
    });
    try expect_success("[coreweave_iam_service_account(id = 'ci', organization_id = id, active = False, display_name = '" ++ "a" ** 63 ++ "') for id in ['a1b2c3', 'a1b2c4']]");
}

test "the rules of an access policy" {
    const users = "users = ['organizations/a1b2c3/users/u" ++ "' + str(i) for i in range(";
    const groups = "groups = ['organizations/a1b2c3/groups/g" ++ "' + str(i) for i in range(";
    const actions = "actions = ['read_auth'], ";
    const accounts = "accounts = [coreweave_iam_service_account(id = 'a' + str(i), organization_id = 'a1b2c3') for i in range(";
    try expect_failures(&.{
        .{ "coreweave_iam_access_policy(access_policy_id = 'a-', organization_id = 'a1b2c3')", access_message ++ "access_policy_id: \"a-\"" ++ not_id },
        .{ "coreweave_iam_access_policy(access_policy_id = 'a', organization_id = 'a1b2c3', description = 'a\\n')", access_message ++ "description: the text has a control character, or is not UTF-8" },
        .{ access_policy("[IamAccessPolicyRule(" ++ actions ++ ") for i in range(26)]"), access_message ++ "rules: 26 rules are more than 25" },
        .{ access_rule("actions = []"), access_message ++ "rules[0].actions: the rule needs an action" },
        .{ access_rule("actions = ['']"), access_message ++ "rules[0].actions: \"\"" ++ not_text },
        .{ access_rule("actions = ['a', 'a']"), access_message ++ "rules[0].actions: the list has a twice" },
        .{ access_rule("actions = [str(i) for i in range(101)]"), access_message ++ "rules[0].actions: 101 actions are more than 100" },
        .{ access_rule(actions ++ "users = ['u@example.com']"), access_message ++ "rules[0].users: \"u@example.com\" is not the name of a user such as organizations/a1b2c3/users/<user>" },
        .{ access_rule(actions ++ "users = ['organizations/a1b2c3/users/u'] * 2"), access_message ++ "rules[0].users: the list has organizations/a1b2c3/users/u twice" },
        .{ access_rule(actions ++ users ++ "501)]"), access_message ++ "rules[0].users: 501 users are more than 500" },
        .{ access_rule(actions ++ "groups = ['organizations/a1b2c3/users/u']"), access_message ++ "rules[0].groups: \"organizations/a1b2c3/users/u\" is not the name of a group such as organizations/a1b2c3/groups/<group>" },
        .{ access_rule(actions ++ "groups = ['organizations/a1b2c3/groups/g'] * 2"), access_message ++ "rules[0].groups: the list has organizations/a1b2c3/groups/g twice" },
        .{ access_rule(actions ++ groups ++ "251)]"), access_message ++ "rules[0].groups: 251 groups are more than 250" },
        .{ access_rule(actions ++ "service_accounts = [ci, ci]"), access_message ++ "rules[0].service_accounts[1]: the list has it already" },
        .{ accounts ++ "501)]\n" ++ access_rule(actions ++ "service_accounts = accounts"), access_message ++ "rules[0].service_accounts: 501 service accounts are more than 500" },
        .{ "other = coreweave_iam_service_account(id = 'x', organization_id = 'zzzzzz')\n" ++ access_rule(actions ++ "service_accounts = [other]"), access_message ++ "rules[0].service_accounts: x is in the organization zzzzzz, and not in a1b2c3" },
        .{ access_policy("[]") ++ "\ncoreweave_iam_access_policy(access_policy_id = 'a', organization_id = 'a1b2c3')", "coreweave_iam_access_policy: a.star:23:28 already declares one with the same access_policy_id and organization_id" },
    });
    try expect_success(accounts ++ "500)]\n" ++ access_policy("[IamAccessPolicyRule(actions = [str(i) for i in range(100)], " ++ users ++ "500)], " ++ groups ++ "250)], service_accounts = accounts)] + [IamAccessPolicyRule(" ++ actions ++ ") for i in range(24)]"));
}

test "an issuer of tokens, and the trust in its tokens" {
    const issuer = "issuer_url = 'https://issuer.example.com', ";
    try expect_failures(&.{
        .{ oidc_config("name = 'git hub', audience = 'a', " ++ issuer), oidc_message ++ "name: \"git hub\" can have only ASCII letters, digits and these characters: -_" },
        .{ oidc_config("name = '" ++ "a" ** 256 ++ "', audience = 'a', " ++ issuer), oidc_message ++ "name: the text has 256 characters, and the limit is 255" },
        .{ oidc_config("name = 'a', audience = 'a', issuer_url = 'http://issuer.example.com'"), oidc_message ++ "issuer_url: \"http://issuer.example.com\" is not a URL such as https://token.actions.githubusercontent.com, with 1024 characters or fewer. Only an issuer on this computer can have http://" },
        .{ oidc_config("name = 'a', audience = '', " ++ issuer), oidc_message ++ "audience: the text is empty" },
        .{ oidc_config("name = 'a', audience = '" ++ "a" ** 1025 ++ "', " ++ issuer), oidc_message ++ "audience: the text has 1025 characters, and the limit is 1024" },
        .{ oidc_config("name = 'a', audience = 'a', description = '', " ++ issuer), oidc_message ++ "description: the text is empty" },
        .{ good_oidc_config ++ unnamed(good_oidc_config), "coreweave_workload_federation_oidc_config: a.star:22:48 already declares one with the same name" },
        .{ trust("id = '1', cel = 'true'"), trust_message ++ "id: \"1\"" ++ not_id },
        .{ trust("id = 'a', cel = ' '"), trust_message ++ "cel: \" \" is not a text with 4096 characters or fewer, and not only white space" },
        .{ trust("id = 'a', cel = 'true', description = '" ++ "a" ** 2049 ++ "'"), trust_message ++ "description: the text has 2049 characters, and the limit is 2048" },
        .{ trust("id = 'a', cel = 'true'") ++ "\ncoreweave_iam_service_account_oidc_trust_config(id = 'a', service_account = ci, workload_federation_oidc_config = idp, cel = 'false')", "coreweave_iam_service_account_oidc_trust_config: a.star:24:48 already declares one with the same id and service_account" },
    });
    try expect_success(trust("id = 'a', cel = 'claims.sub ==\\n\"a\"', description = '" ++ "a" ** 2048 ++ "'"));
    try expect_success(trust("id = 'a', cel = '" ++ "a" ** 4096 ++ "'"));
}

test "who can use a namespace of the registry" {
    try expect_failures(&.{
        .{ "coreweave_container_registry_namespace(name = '', zone = 'US-EAST-04A')", namespace_message ++ "name: \"\"" ++ not_text },
        .{ namespace ++ unnamed(namespace), "coreweave_container_registry_namespace: a.star:22:48 already declares one with the same name and zone" },
        .{ registry_access("policy_sets = {'': ContainerRegistryPolicySet(identity_selector = 'ANONYMOUS', rules = {})}"), registry_message ++ "policy_sets: a key is empty" },
        .{ registry_access("policy_sets = {'a': ContainerRegistryPolicySet(identity_selector = 'ANONYMOUS', rules = {'': ContainerRegistryPolicyRule(expression = 'true')})}"), registry_message ++ "policy_sets.a.rules: a key is empty" },
        .{ registry_access("policy_sets = {'a': ContainerRegistryPolicySet(identity_selector = 'ANONYMOUS', rules = {'b': ContainerRegistryPolicyRule(expression = '')})}"), registry_message ++ "policy_sets.a.rules.b.expression: \"\" is not a text with 4096 characters or fewer, and not only white space" },
        .{ registry_access(policy_sets("129")), registry_message ++ "policy_sets: 129 rules are more than 128" },
        .{ registry_networks(""), registry_message ++ "request_ip_acl: it needs allow_cidrs or deny_cidrs" },
        .{ registry_networks("allow_cidrs = ['x']"), registry_message ++ "request_ip_acl.allow_cidrs: \"x\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/48" },
        .{ registry_networks("allow_cidrs = ['10.0.0.1/8']"), registry_message ++ "request_ip_acl.allow_cidrs: 10.0.0.1/8 does not start at the first address of its block" },
        .{ registry_networks("deny_cidrs = ['::ffff:a00:0/104']"), registry_message ++ "request_ip_acl.deny_cidrs: write ::ffff:a00:0/104 as an IPv4 block" },
        .{ registry_networks("allow_cidrs = ['2001:db8::/32', '2001:DB8::/32']"), registry_message ++ "request_ip_acl.allow_cidrs: write 2001:DB8::/32 as 2001:db8::/32" },
        .{ registry_networks("deny_cidrs = ['10.0.0.0/8', '10.0.0.0/8']"), registry_message ++ "request_ip_acl.deny_cidrs: the list has 10.0.0.0/8 twice" },
        .{ registry_networks("allow_cidrs = ['10.0.' + str(i) + '.0/24' for i in range(128)], deny_cidrs = ['10.1.0.0/16']"), registry_message ++ "request_ip_acl: 129 networks are more than 128" },
        .{ "coreweave_container_registry_namespace(name = 'a', zone = 'US-EAST-04A', initial_access_configuration = ContainerRegistryInitialAccessConfiguration(policy_sets = {}, request_ip_acl = ContainerRegistryRequestIpAcl()))", namespace_message ++ "initial_access_configuration.request_ip_acl: it needs allow_cidrs or deny_cidrs" },
        .{ registry_access("policy_sets = {}") ++ "\ncoreweave_container_registry_access_configuration(namespace = images, policy_sets = {})", "coreweave_container_registry_access_configuration: a.star:23:50 already declares one with the same namespace" },
    });
    try expect_success(registry_access(policy_sets("128") ++ ", request_ip_acl = ContainerRegistryRequestIpAcl(allow_cidrs = ['10.0.' + str(i) + '.0/24' for i in range(127)], deny_cidrs = ['2001:db8::/32'])"));
    try expect_success("[coreweave_container_registry_namespace(name = 'a', zone = zone, storage_quota_bytes = 0, initial_access_configuration = ContainerRegistryInitialAccessConfiguration(policy_sets = {})) for zone in ['US-EAST-04A', 'US-EAST-04B']]");
}

test "the images that the registry deletes" {
    try expect_failures(&.{
        .{ cleanup("{'a': ContainerRegistryLifecycleRule(regex = '.*')}"), cleanup_message ++ "rules.a: the rule needs older_than or keep_newest" },
        .{ cleanup("{'': ContainerRegistryLifecycleRule(regex = '.*', keep_newest = 1)}"), cleanup_message ++ "rules: a key is empty" },
        .{ cleanup("{'a': ContainerRegistryLifecycleRule(regex = '', keep_newest = 1)}"), cleanup_message ++ "rules.a.regex: \"\"" ++ not_text },
        .{ cleanup("{'a': ContainerRegistryLifecycleRule(regex = '.*', older_than = '30d')}"), cleanup_message ++ "rules.a.older_than: \"30d\" is not a number of seconds such as 2592000s" },
        .{ cleanup("{'a': ContainerRegistryLifecycleRule(regex = '.*', keep_newest = 0)}"), cleanup_message ++ "rules.a.keep_newest: 0 is not between 1 and 100" },
        .{ cleanup("{'a': ContainerRegistryLifecycleRule(regex = '.*', keep_newest = 101)}"), cleanup_message ++ "rules.a.keep_newest: 101 is not between 1 and 100" },
        .{ cleanup("{}") ++ "\ncoreweave_container_registry_lifecycle_policy(namespace = images, rules = {})", "coreweave_container_registry_lifecycle_policy: a.star:23:46 already declares one with the same namespace" },
    });
    try expect_success(cleanup("{'a': ContainerRegistryLifecycleRule(regex = '.*', older_than = '1s', keep_newest = 100), 'b': ContainerRegistryLifecycleRule(regex = 'pr-', keep_newest = 1)}"));
}
