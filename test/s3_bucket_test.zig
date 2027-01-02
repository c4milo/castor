//! The mistakes in the settings of a bucket, and the settings that are right at the edge of a rule.
const std = @import("std");
const support = @import("mistake_support.zig");

/// The start of a call for a bucket. A case adds the settings and the parenthesis.
const bucket = "aws.s3_bucket(name = 'files', region = virginia, ";
const versioned = bucket ++ "versioning = 'Enabled', ";
const rule = versioned ++ "lifecycle_rules = [LifecycleRule(";
const cors_rule = bucket ++ "cors_rules = [CorsRule(";
/// For a rule that needs these two and has another mistake.
const cors_start = cors_rule ++ "allowed_methods = ['GET'], allowed_origins = ['*'], ";

/// Other buckets, for the logs and for the copies.
const others =
    \\logs = aws.s3_bucket(name = "logs", region = virginia)
    \\locked = aws.s3_bucket(name = "locked", region = ireland, versioning = "Enabled", object_lock_configuration = ObjectLockConfiguration())
    \\copy = aws.s3_bucket(name = "copy", region = ireland, versioning = "Enabled")
    \\
;

/// The start of a call with a replication rule. A case adds the rest of the rule and the brackets.
const replication = others ++ versioned ++ "replication_role = role, replication_rules = [ReplicationRule(priority = 1, ";
const to_copy = "destination = ReplicationDestination(bucket = copy)";

test "encryption" {
    const encryption = bucket ++ "bucket_encryption = BucketEncryption(";
    const arn = "arn:aws:kms:us-east-1:222222222222:key/1234abcd-12ab-34cd-56ef-1234567890ab";
    const far_arn = "arn:aws:kms:eu-west-1:222222222222:alias/files";
    try support.expect_failures(&.{
        .{ encryption ++ "sse_algorithm = 'aws:kms', kms_master_key_id = 'files'))", "aws.s3_bucket: for parameter bucket_encryption.kms_master_key_id: \"files\" is not the ID, the ARN or the alias of a KMS key, such as alias/database" },
        .{ encryption ++ "sse_algorithm = 'AES256', kms_master_key_id = 'alias/files'))", "aws.s3_bucket: for parameter bucket_encryption.kms_master_key_id: AES256 takes no key of KMS" },
        .{ encryption ++ "sse_algorithm = 'aws:kms', kms_master_key_id = '" ++ far_arn ++ "'))", "aws.s3_bucket: for parameter bucket_encryption.kms_master_key_id: the key is in eu-west-1, and not in us-east-1" },
        .{ encryption ++ "sse_algorithm = 'AES256', bucket_key_enabled = True))", "aws.s3_bucket: for parameter bucket_encryption.bucket_key_enabled: it needs sse_algorithm = \"aws:kms\", and not \"AES256\"" },
        .{ encryption ++ "sse_algorithm = 'aws:kms:dsse', bucket_key_enabled = True))", "aws.s3_bucket: for parameter bucket_encryption.bucket_key_enabled: it needs sse_algorithm = \"aws:kms\", and not \"aws:kms:dsse\"" },
    });
    for ([_][]const u8{
        "sse_algorithm = 'AES256'",
        "sse_algorithm = 'aws:kms'",
        "sse_algorithm = 'aws:kms', kms_master_key_id = '" ++ arn ++ "', bucket_key_enabled = True",
        "sse_algorithm = 'aws:kms:dsse', kms_master_key_id = 'alias/files'",
    }) |fields| try expect_right(encryption, fields, "))");
}

test "ownership and public access" {
    try support.expect_failure(bucket ++ "object_ownership = 'BucketOwner')", "\"BucketOwner\" is not a ObjectOwnership, want \"BucketOwnerEnforced\", \"BucketOwnerPreferred\" or \"ObjectWriter\"");
    for ([_][]const u8{
        "object_ownership = 'BucketOwnerPreferred'",
        "public_access_block_configuration = PublicAccessBlockConfiguration()",
        "public_access_block_configuration = PublicAccessBlockConfiguration(block_public_policy = False, restrict_public_buckets = False)",
    }) |fields| try expect_right(bucket, fields, ")");
}

test "the website" {
    const site = bucket ++ "website_configuration = WebsiteConfiguration(";
    const no_page = " is not the name of a page without \"/\", such as index.html";
    try support.expect_failures(&.{
        .{ site ++ "index_document = ''))", "aws.s3_bucket: for parameter website_configuration.index_document: \"\"" ++ no_page },
        .{ site ++ "index_document = 'a/index.html'))", "aws.s3_bucket: for parameter website_configuration.index_document: \"a/index.html\"" ++ no_page },
        .{ site ++ "index_document = 'index.html', error_document = ''))", "aws.s3_bucket: for parameter website_configuration.error_document: \"\" is not a text in UTF-8 of 1 to 1024 bytes, without control characters" },
    });
    try expect_right(site, "index_document = 'index.html', error_document = 'errors/404.html'", "))");
}

test "object lock" {
    const lock = "object_lock_configuration = ObjectLockConfiguration(";
    const retention = versioned ++ lock ++ "default_retention = DefaultRetention(mode = 'GOVERNANCE'";
    try support.expect_failures(&.{
        .{ bucket ++ lock ++ "))", "aws.s3_bucket: for parameter object_lock_configuration: it needs versioning = \"Enabled\"" },
        .{ bucket ++ "versioning = 'Suspended', " ++ lock ++ "))", "aws.s3_bucket: for parameter object_lock_configuration: it needs versioning = \"Enabled\"" },
        .{ retention ++ ")))", "aws.s3_bucket: for parameter object_lock_configuration.default_retention: it needs exactly one of days and years" },
        .{ retention ++ ", days = 1, years = 1)))", "aws.s3_bucket: for parameter object_lock_configuration.default_retention: it needs exactly one of days and years" },
        .{ retention ++ ", days = 0)))", "aws.s3_bucket: for parameter object_lock_configuration.default_retention.days: 0 is not between 1 and 36500" },
        .{ retention ++ ", days = 36501)))", "aws.s3_bucket: for parameter object_lock_configuration.default_retention.days: 36501 is not between 1 and 36500" },
        .{ retention ++ ", years = 101)))", "aws.s3_bucket: for parameter object_lock_configuration.default_retention.years: 101 is not between 1 and 100" },
    });
    try expect_right(versioned, lock, "))");
    for ([_][]const u8{ ", days = 1", ", days = 36500", ", years = 100" }) |fields| try expect_right(retention, fields, ")))");
}

test "access logs" {
    const logging = others ++ bucket ++ "logging_configuration = LoggingConfiguration(destination_bucket = ";
    const encrypted = "secret = aws.s3_bucket(name = 'secret', region = virginia, bucket_encryption = BucketEncryption(sse_algorithm = 'aws:kms'))\n";
    const locked = "locked_logs = aws.s3_bucket(name = 'locked-logs', region = virginia, versioning = 'Enabled', object_lock_configuration = ObjectLockConfiguration())\n";
    try support.expect_failures(&.{
        .{ logging ++ "copy))", "aws.s3_bucket: for parameter logging_configuration.destination_bucket: copy is in another account or region" },
        .{ encrypted ++ logging ++ "secret))", "aws.s3_bucket: for parameter logging_configuration.destination_bucket: secret has the encryption aws:kms, and a bucket for logs needs AES256" },
        .{ locked ++ logging ++ "locked_logs))", "aws.s3_bucket: for parameter logging_configuration.destination_bucket: locked-logs has object_lock_configuration, and S3 writes no logs to such a bucket" },
        .{ logging ++ "logs, log_file_prefix = ''))", "aws.s3_bucket: for parameter logging_configuration.log_file_prefix: \"\" is not a text in UTF-8 of 1 to 1024 bytes, without control characters" },
    });
    for ([_][]const u8{ "logs", "logs, log_file_prefix = 'files/'" }) |fields| try expect_right(logging, fields, "))");
}

test "the filters of a lifecycle rule" {
    const end = ", expiration_in_days = 1)])";
    const at = "aws.s3_bucket: for parameter lifecycle_rules[0]";
    try support.expect_failures(&.{
        .{ rule ++ "id = ''" ++ end, at ++ ".id: the text is empty" },
        .{ rule ++ "id = '" ++ "a" ** 256 ++ "'" ++ end, at ++ ".id: the text has 256 characters, and the limit is 255" },
        .{ versioned ++ "lifecycle_rules = [LifecycleRule(id = 'a', expiration_in_days = 1)] * 2)", "aws.s3_bucket: for parameter lifecycle_rules[1].id: \"a\" is the ID of lifecycle_rules[0] already" },
        .{ versioned ++ "lifecycle_rules = [LifecycleRule(expiration_in_days = 1)] * 1001)", "aws.s3_bucket: for parameter lifecycle_rules: 1001 elements are more than 1000" },
        .{ rule ++ "prefix = ''" ++ end, at ++ ".prefix: \"\" is not a text in UTF-8 of 1 to 1024 bytes, without control characters" },
        .{ rule ++ "tag_filters = {str(i): '' for i in range(11)}" ++ end, at ++ ".tag_filters: 11 tags are more than 10, the most for an object" },
        .{ rule ++ "tag_filters = {'': 'a'}" ++ end, at ++ ".tag_filters: the text is empty" },
        .{ rule ++ "tag_filters = {'a': 'b\\n'}" ++ end, at ++ ".tag_filters: the value of a has a control character, or is not UTF-8" },
        .{ rule ++ "tag_filters = {'a': '" ++ "b" ** 257 ++ "'}" ++ end, at ++ ".tag_filters: the value of a has 257 characters, and the limit is 256" },
        .{ rule ++ "tag_filters = {'a': 'b'}, abort_incomplete_multipart_upload = AbortIncompleteMultipartUpload(days_after_initiation = 1))])", at ++ ".tag_filters: S3 does not take it together with abort_incomplete_multipart_upload" },
        .{ rule ++ "tag_filters = {'a': 'b'}, expired_object_delete_marker = True)])", at ++ ".tag_filters: S3 does not take it together with expired_object_delete_marker" },
        .{ rule ++ "object_size_less_than = 5, abort_incomplete_multipart_upload = AbortIncompleteMultipartUpload(days_after_initiation = 1))])", at ++ ".object_size_less_than: S3 does not take it together with abort_incomplete_multipart_upload" },
        .{ rule ++ "object_size_greater_than = 5, expired_object_delete_marker = True)])", at ++ ".object_size_greater_than: S3 does not take it together with expired_object_delete_marker" },
        .{ rule ++ "object_size_less_than = 0" ++ end, at ++ ".object_size_less_than: 0 is not between 1 and 54975581388800" },
        .{ rule ++ "object_size_greater_than = 54975581388801" ++ end, at ++ ".object_size_greater_than: 54975581388801 is not between 0 and 54975581388800" },
        .{ rule ++ "object_size_greater_than = 5, object_size_less_than = 5" ++ end, at ++ ".object_size_greater_than: 5 is not less than object_size_less_than, which is 5" },
    });
    for ([_][]const u8{
        "id = '" ++ "a" ** 255 ++ "', prefix = '" ++ "a" ** 1024 ++ "'",
        "tag_filters = {'Name': '" ++ "b" ** 256 ++ "'}",
        "tag_filters = {str(i): '' for i in range(10)}",
        "object_size_greater_than = 0, object_size_less_than = 54975581388800",
    }) |fields| try expect_right(rule, fields, end);
    try expect_right(versioned, "lifecycle_rules = [LifecycleRule(expiration_in_days = 1)] * 1000", ")");
}

test "the actions of a lifecycle rule" {
    const at = "aws.s3_bucket: for parameter lifecycle_rules[0]";
    const no_versions = bucket ++ "lifecycle_rules = [LifecycleRule(";
    const no_effect = ": it has no effect without versioning. Set versioning = \"Enabled\" for the bucket";
    try support.expect_failures(&.{
        .{ rule ++ "prefix = 'a')])", at ++ ": the rule needs an action, such as transitions or expiration_in_days" },
        .{ rule ++ "expiration_in_days = 0)])", at ++ ".expiration_in_days: 0 is not between 1 and 2147483647" },
        .{ rule ++ "expiration_in_days = 1, expired_object_delete_marker = True)])", at ++ ".expired_object_delete_marker: S3 does not take it together with expiration_in_days" },
        .{ rule ++ "noncurrent_version_expiration = NoncurrentVersionExpiration(noncurrent_days = 0))])", at ++ ".noncurrent_version_expiration.noncurrent_days: 0 is not between 1 and 2147483647" },
        .{ rule ++ "noncurrent_version_expiration = NoncurrentVersionExpiration(noncurrent_days = 1, newer_noncurrent_versions = 101))])", at ++ ".noncurrent_version_expiration.newer_noncurrent_versions: 101 is not between 1 and 100" },
        .{ rule ++ "noncurrent_version_transitions = [NoncurrentVersionTransition(storage_class = 'GLACIER', transition_in_days = 1, newer_noncurrent_versions = 0)])])", at ++ ".noncurrent_version_transitions[0].newer_noncurrent_versions: 0 is not between 1 and 100" },
        .{ rule ++ "abort_incomplete_multipart_upload = AbortIncompleteMultipartUpload(days_after_initiation = 0))])", at ++ ".abort_incomplete_multipart_upload.days_after_initiation: 0 is not between 1 and 2147483647" },
        .{ no_versions ++ "noncurrent_version_expiration = NoncurrentVersionExpiration(noncurrent_days = 1))])", at ++ ".noncurrent_version_expiration" ++ no_effect },
        .{ no_versions ++ "noncurrent_version_transitions = [NoncurrentVersionTransition(storage_class = 'GLACIER', transition_in_days = 1)])])", at ++ ".noncurrent_version_transitions" ++ no_effect },
        .{ no_versions ++ "expired_object_delete_marker = True)])", at ++ ".expired_object_delete_marker" ++ no_effect },
    });
    for ([_][]const u8{
        "status = 'Disabled', expired_object_delete_marker = True",
        "noncurrent_version_expiration = NoncurrentVersionExpiration(noncurrent_days = 1, newer_noncurrent_versions = 100)",
        "prefix = 'a', abort_incomplete_multipart_upload = AbortIncompleteMultipartUpload(days_after_initiation = 1)",
    }) |fields| try expect_right(rule, fields, ")])");
    try expect_right(no_versions, "expiration_in_days = 1", ")])");
    try expect_right(bucket ++ "versioning = 'Suspended', lifecycle_rules = [LifecycleRule(", "expired_object_delete_marker = True", ")])");
}

/// The list of transitions with these classes and days.
fn transitions(comptime list: []const struct { []const u8, []const u8 }) []const u8 {
    comptime var text: []const u8 = "transitions = [";
    inline for (list) |transition| text = text ++ "Transition(storage_class = '" ++ transition[0] ++ "', transition_in_days = " ++ transition[1] ++ "), ";
    return text ++ "]";
}

test "the order and the days of transitions" {
    const at = "aws.s3_bucket: for parameter lifecycle_rules[0]";
    const noncurrent = "noncurrent_version_transitions = [NoncurrentVersionTransition(storage_class = 'GLACIER_IR', transition_in_days = 4)";
    try support.expect_failures(&.{
        .{ rule ++ comptime transitions(&.{.{ "STANDARD", "1" }}) ++ ")])", "\"STANDARD\" is not a TransitionStorageClass (did you mean \"STANDARD_IA\"?)" },
        .{ rule ++ comptime transitions(&.{ .{ "GLACIER", "1" }, .{ "GLACIER", "200" } }) ++ ")])", at ++ ".transitions[1].storage_class: another transition of the rule moves the objects to GLACIER already" },
        .{ rule ++ comptime transitions(&.{ .{ "GLACIER", "1" }, .{ "STANDARD_IA", "200" } }) ++ ")])", at ++ ".transitions[1].storage_class: S3 cannot move an object from GLACIER, where the rule moves it after 1 days, to STANDARD_IA" },
        .{ rule ++ comptime transitions(&.{ .{ "ONEZONE_IA", "1" }, .{ "GLACIER_IR", "200" } }) ++ ")])", at ++ ".transitions[1].storage_class: S3 cannot move an object from ONEZONE_IA, where the rule moves it after 1 days, to GLACIER_IR" },
        // The example in the documents of AWS.
        .{ rule ++ comptime transitions(&.{ .{ "GLACIER_IR", "4" }, .{ "DEEP_ARCHIVE", "93" } }) ++ ")])", at ++ ".transitions[1].transition_in_days: 93 is too early. The rule moves the objects to GLACIER_IR after 4 days, and to DEEP_ARCHIVE after 94 days or more" },
        // The later transition comes first in the list.
        .{ rule ++ comptime transitions(&.{ .{ "GLACIER", "29" }, .{ "STANDARD_IA", "0" } }) ++ ")])", at ++ ".transitions[0].transition_in_days: 29 is too early. The rule moves the objects to STANDARD_IA after 0 days, and to GLACIER after 30 days or more" },
        .{ rule ++ comptime transitions(&.{ .{ "INTELLIGENT_TIERING", "5" }, .{ "GLACIER", "5" } }) ++ ")])", at ++ ".transitions[1].transition_in_days: 5 is too early. The rule moves the objects to INTELLIGENT_TIERING after 5 days, and to GLACIER after 6 days or more" },
        .{ rule ++ comptime transitions(&.{.{ "GLACIER", "30" }}) ++ ", expiration_in_days = 30)])", at ++ ".expiration_in_days: 30 is not after the transition to GLACIER, which is after 30 days" },
        .{ rule ++ noncurrent ++ ", NoncurrentVersionTransition(storage_class = 'GLACIER', transition_in_days = 93)])])", at ++ ".noncurrent_version_transitions[1].transition_in_days: 93 is too early. The rule moves the objects to GLACIER_IR after 4 days, and to GLACIER after 94 days or more" },
        .{ rule ++ noncurrent ++ "], noncurrent_version_expiration = NoncurrentVersionExpiration(noncurrent_days = 4))])", at ++ ".noncurrent_version_expiration.noncurrent_days: 4 is not after the transition to GLACIER_IR, which is after 4 days" },
    });
    for ([_][]const u8{
        comptime transitions(&.{.{ "STANDARD_IA", "0" }}) ++ ", expiration_in_days = 1",
        comptime transitions(&.{ .{ "STANDARD_IA", "0" }, .{ "GLACIER_IR", "30" }, .{ "GLACIER", "120" }, .{ "DEEP_ARCHIVE", "210" } }) ++ ", expiration_in_days = 211",
        comptime transitions(&.{ .{ "DEEP_ARCHIVE", "94" }, .{ "GLACIER_IR", "4" } }),
        comptime transitions(&.{ .{ "INTELLIGENT_TIERING", "5" }, .{ "GLACIER", "6" } }),
        noncurrent ++ "], noncurrent_version_expiration = NoncurrentVersionExpiration(noncurrent_days = 5)",
        // The current versions and the noncurrent ones have days of their own.
        comptime transitions(&.{.{ "GLACIER", "90" }}) ++ ", " ++ noncurrent ++ "]",
    }) |fields| try expect_right(rule, fields, ")])");
}

test "CORS rules" {
    const at = "aws.s3_bucket: for parameter cors_rules[0]";
    try support.expect_failures(&.{
        .{ cors_rule ++ "allowed_methods = [], allowed_origins = ['*'])])", at ++ ".allowed_methods: the rule needs a method" },
        .{ cors_rule ++ "allowed_methods = ['GET', 'PUT', 'GET'], allowed_origins = ['*'])])", at ++ ".allowed_methods[2]: the list has it already" },
        .{ cors_rule ++ "allowed_methods = ['PATCH'], allowed_origins = ['*'])])", "\"PATCH\" is not a CorsMethod, want \"GET\", \"PUT\", \"HEAD\", \"POST\" or \"DELETE\"" },
        .{ cors_rule ++ "allowed_methods = ['GET'], allowed_origins = [])])", at ++ ".allowed_origins: the rule needs an origin" },
        .{ cors_rule ++ "allowed_methods = ['GET'], allowed_origins = ['https://example.com/'])])", at ++ ".allowed_origins: \"https://example.com/\" is not an origin such as https://www.example.com, without a path and with one * at most" },
        .{ cors_start ++ "allowed_headers = ['x-*-*'])])", at ++ ".allowed_headers: \"x-*-*\" is not the name of a header, with one * at most" },
        .{ cors_start ++ "exposed_headers = ['*'])])", at ++ ".exposed_headers: \"*\" is not the name of a header such as ETag" },
        .{ cors_start ++ "max_age = 2147483648)])", at ++ ".max_age: 2147483648 is not between 0 and 2147483647" },
        .{ cors_start ++ "id = 'a')] * 2)", "aws.s3_bucket: for parameter cors_rules[1].id: \"a\" is the ID of cors_rules[0] already" },
        .{ cors_start ++ ")] * 101)", "aws.s3_bucket: for parameter cors_rules: 101 rules are more than 100" },
    });
    try expect_right(cors_start, "allowed_headers = ['*'], exposed_headers = ['ETag'], max_age = 0", ")] * 100)");
}

test "replication" {
    const at = "aws.s3_bucket: for parameter replication_rules[0]";
    const needs_versions = "aws.s3_bucket: for parameter replication_rules: they need versioning = \"Enabled\"";
    const one_rule = "replication_rules = [ReplicationRule(priority = 1, " ++ to_copy ++ ")])";
    const encrypted = others ++ versioned ++ "bucket_encryption = BucketEncryption(sse_algorithm = 'aws:kms'), replication_role = role, replication_rules = [ReplicationRule(priority = 1, destination = ReplicationDestination(bucket = copy";
    const second_rule = "), ReplicationRule(priority = 1, destination = ReplicationDestination(bucket = ";
    try support.expect_failures(&.{
        .{ versioned ++ "replication_role = role)", "aws.s3_bucket: for parameter replication_role: it needs replication_rules" },
        .{ others ++ versioned ++ one_rule, "aws.s3_bucket: for parameter replication_rules: they need replication_role, the role that S3 assumes to copy the objects" },
        .{ others ++ versioned ++ "replication_role = test_role, " ++ one_rule, "aws.s3_bucket: for parameter replication_role: a is in another account" },
        .{ others ++ bucket ++ "replication_role = role, " ++ one_rule, needs_versions },
        .{ others ++ bucket ++ "versioning = 'Suspended', replication_role = role, " ++ one_rule, needs_versions },
        .{ others ++ versioned ++ "replication_role = role, replication_rules = [ReplicationRule(priority = 2147483648, " ++ to_copy ++ ")])", at ++ ".priority: 2147483648 is not between 0 and 2147483647" },
        .{ replication ++ "id = 'a', " ++ to_copy ++ ")] * 2)", "aws.s3_bucket: for parameter replication_rules[1].id: \"a\" is the ID of replication_rules[0] already" },
        .{ replication ++ to_copy ++ second_rule ++ "copy))])", "aws.s3_bucket: for parameter replication_rules[1].priority: replication_rules[0] has the priority 1 already" },
        .{ replication ++ to_copy ++ second_rule ++ "locked))])", "aws.s3_bucket: for parameter replication_rules[1].priority: replication_rules[0] has the priority 1 already" },
        .{ replication ++ "id = '\u{e9}', " ++ to_copy ++ ")])", at ++ ".id: \"\u{e9}\" is not an ID of 1 to 255 ASCII characters, without control characters" },
        .{ replication ++ "tag_filters = {'': 'a'}, " ++ to_copy ++ ")])", at ++ ".tag_filters: the text is empty" },
        .{ replication ++ "tag_filters = {'a': 'b'}, delete_marker_replication = 'Enabled', " ++ to_copy ++ ")])", at ++ ".delete_marker_replication: S3 does not copy delete markers for a rule with tag_filters" },
        .{ "far = aws.s3_bucket(name = 'far', region = aws.region(account = test, name = 'us-east-1'), versioning = 'Enabled')\n" ++ replication ++ "destination = ReplicationDestination(bucket = far))])", at ++ ".destination.bucket: far is in another account. castor cannot declare that yet" },
        .{ replication ++ "destination = ReplicationDestination(bucket = logs))])", at ++ ".destination.bucket: logs needs versioning = \"Enabled\"" },
        .{ others ++ versioned ++ "object_lock_configuration = ObjectLockConfiguration(), replication_role = role, " ++ one_rule, at ++ ".destination.bucket: copy needs object_lock_configuration, because files has it" },
        .{ replication ++ "destination = ReplicationDestination(bucket = copy, replica_kms_key_id = 'arn:aws:kms:us-east-1:222222222222:alias/files'))])", at ++ ".destination.replica_kms_key_id: the key is in us-east-1, and not in eu-west-1" },
        .{ encrypted ++ ", replica_kms_key_id = 'alias/files'))])", at ++ ".destination.replica_kms_key_id: \"alias/files\" is not an ARN. S3 needs the ARN of the key or of its alias here" },
        .{ encrypted ++ "))])", at ++ ".destination: it needs replica_kms_key_id, because files has the encryption aws:kms. Without a key for the copies, S3 does not copy the objects" },
    });
    try support.expect_parts(encrypted ++ "))])", .{
        .headline = "destination needs replica_kms_key_id, because files has the encryption aws:kms",
        .note = "without a key for the copies, S3 does not copy the objects",
        .help = "Set replica_kms_key_id to the ARN of a key in the region of copy",
    });
    try expect_right(replication, "tag_filters = {'a': 'b'}, " ++ to_copy, ")])");
    try expect_right(replication, "delete_marker_replication = 'Enabled', prefix = 'a/', destination = ReplicationDestination(bucket = copy, storage_class = 'STANDARD')", ")])");
    try expect_right(encrypted, ", replica_kms_key_id = 'arn:aws:kms:eu-west-1:222222222222:alias/files'", "))])");
    try expect_right(replication, "id = '" ++ "a" ** 255 ++ "', " ++ to_copy ++ "), ReplicationRule(priority = 2, destination = ReplicationDestination(bucket = copy)", ")])");
}

/// Expects no failure of a call that is `start`, `fields` and `end` together.
fn expect_right(comptime start: []const u8, fields: []const u8, comptime end: []const u8) !void {
    const source = try std.mem.concat(std.testing.allocator, u8, &.{ start, fields, end });
    defer std.testing.allocator.free(source);
    try support.expect_success(source);
}
