//! Databases of RDS: `aws_db_subnet_group`, `aws_db_parameter_group` and `aws_db_instance`. No argument takes the password of
//! the master user, because everyone who can read the file could read it too. RDS makes one and keeps it in Secrets Manager.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const database_storage = @import("database_storage.zig");
const database_window = @import("database_window.zig");
const dique = @import("dique");
const ec2_instance = @import("ec2_instance.zig");
const kms_key = @import("kms_key.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const scope_module = @import("../scope.zig");
const security_group = @import("security_group.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const Window = database_window.Window;
const text_module = dique.text;

/// castor offers only these engines of RDS. The rules for the storage and the names of the others differ.
pub const Engine = enum { postgres, mysql, mariadb };

pub const StorageType = database_storage.StorageType;

const Parameters = alondra.Dict([]const u8, []const u8);
const no_parameters: Parameters = .{ .entries = &.{} };

const description_rule: Rule = .{ .text = .{ .characters_max = limits.database_text_characters_max } };

/// The logs that an engine can send to CloudWatch.
const log_types: std.EnumArray(Engine, []const []const u8) = .init(.{
    .postgres = &.{ "postgresql", "upgrade", "iam-db-auth-error" },
    .mysql = &.{ "audit", "error", "general", "slowquery", "iam-db-auth-error" },
    .mariadb = &.{ "audit", "error", "general", "slowquery", "iam-db-auth-error" },
});

/// AWS::RDS::DBSubnetGroup
pub const DbSubnetGroup = struct {
    name: []const u8,
    description: []const u8,
    subnets: []const Handle(network.Subnet),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.db_group_name_characters_max, .other_characters = "._- " } },
        .description = description_rule,
        .subnets = Rule{ .non_empty = "the group needs subnets in two availability zones" },
    };

    pub const key: Key = .{ .fields = &.{"name"}, .ignores_case = true };
    pub const parent = "subnets";

    pub fn check(group: DbSubnetGroup, scope: Scope) Error!void {
        try check_first_letter(scope, "name", group.name);
        if (std.ascii.eqlIgnoreCase(group.name, "default")) return scope.refuse("name", "AWS keeps the name default", .{});
        try checks.check_list_in_vpc(scope, group, "subnets", group.subnets);
        const zone = scope.resources.get(group.subnets[0]).availability_zone;
        for (group.subnets[1..]) |subnet| {
            if (!std.mem.eql(u8, scope.resources.get(subnet).availability_zone, zone)) return;
        }
        scope.mistake.headline.print("The subnets are all in {s}, and AWS needs two availability zones", .{zone});
        return scope.refuse("subnets", "all of them are in {s}, and AWS needs two availability zones", .{zone});
    }

    fn has_zone(group: DbSubnetGroup, scope: Scope, zone: []const u8) bool {
        for (group.subnets) |subnet| {
            if (std.mem.eql(u8, scope.resources.get(subnet).availability_zone, zone)) return true;
        }
        return false;
    }
};

/// AWS::RDS::DBParameterGroup
pub const DbParameterGroup = struct {
    name: []const u8,
    region: Handle(location.Region),
    /// The engine and its major version, such as `postgres16`.
    family: []const u8,
    description: []const u8,
    /// castor does not know the parameters, because each version of an engine has its own.
    parameters: Parameters = no_parameters,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = hyphenated_name_rule(limits.db_group_name_characters_max),
        .family = Rule{ .format = .{ .is_valid = is_family, .description = "a family of postgres, mysql or mariadb, such as postgres16 or mysql8.4" } },
        .description = description_rule,
    };

    pub const key: Key = .{ .fields = &.{"name"}, .ignores_case = true };

    pub fn check(group: DbParameterGroup, scope: Scope) Error!void {
        for (group.parameters.entries) |parameter| {
            try dique.check_name(scope, "parameters", parameter.key, limits.database_text_characters_max, "_.-");
            if (parameter.value.len > 0) try dique.check_text(scope, "parameters", parameter.value, limits.database_text_characters_max);
        }
    }
};

/// AWS::RDS::DBInstance
pub const DbInstance = struct {
    name: []const u8,
    engine: Engine,
    /// It has no default, because AWS's own changes with time.
    engine_version: []const u8,
    db_instance_class: []const u8,
    /// In GiB.
    allocated_storage: u32,
    db_subnet_group: Handle(DbSubnetGroup),
    vpc_security_groups: []const Handle(security_group.SecurityGroup),
    master_username: []const u8,
    /// The database that RDS makes in the new instance. Null means none, except that PostgreSQL always has `postgres`.
    db_name: ?[]const u8 = null,
    /// Null means the port of the engine.
    port: ?u16 = null,
    /// AWS's own default depends on the other arguments.
    storage_type: StorageType = .gp3,
    /// The size to which RDS can enlarge the storage. Null means that it does not.
    max_allocated_storage: ?u32 = null,
    iops: ?u32 = null,
    /// In MiB per second.
    storage_throughput: ?u32 = null,
    storage_encrypted: bool = true,
    /// Null means AWS's own key for the account, `aws/rds`.
    kms_key_id: ?[]const u8 = null,
    db_parameter_group: ?Handle(DbParameterGroup) = null,
    multi_az: bool = false,
    availability_zone: ?[]const u8 = null,
    publicly_accessible: bool = false,
    /// In days. With 0, RDS makes no backups.
    backup_retention_period: u32 = 1,
    preferred_backup_window: ?[]const u8 = null,
    preferred_maintenance_window: ?[]const u8 = null,
    auto_minor_version_upgrade: bool = true,
    copy_tags_to_snapshot: bool = false,
    deletion_protection: bool = false,
    enable_iam_database_authentication: bool = false,
    enable_cloudwatch_logs_exports: []const []const u8 = &.{},
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = hyphenated_name_rule(limits.db_instance_name_characters_max),
        .engine_version = Rule{ .format = .{ .is_valid = is_version, .description = "a version such as 16.9 or 8.4.4" } },
        .db_instance_class = Rule{ .format = .{ .is_valid = is_class, .description = "a class such as db.m7g.large" } },
        .allocated_storage = Rule.custom,
        // Without one, AWS uses the default group of the VPC.
        .vpc_security_groups = Rule{ .non_empty = "the database needs a security group" },
        .master_username = Rule.custom,
        .db_name = Rule.custom,
        .port = Rule{ .range = limits.db_port },
        .max_allocated_storage = Rule.custom,
        .iops = Rule.custom,
        .storage_throughput = Rule.custom,
        .kms_key_id = kms_key.rule,
        .availability_zone = Rule.custom,
        .backup_retention_period = Rule{ .range = limits.db_backup_retention_days },
        .preferred_backup_window = Rule.custom,
        .preferred_maintenance_window = Rule.custom,
        .enable_cloudwatch_logs_exports = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"}, .ignores_case = true };
    pub const parent = "db_subnet_group";

    pub fn check(instance: DbInstance, scope: Scope) Error!void {
        try instance.check_names(scope);
        try instance.check_place(scope);
        const storage: database_storage.Storage = .{ .type = instance.storage_type, .size = instance.allocated_storage, .size_max = instance.max_allocated_storage, .iops = instance.iops, .throughput = instance.storage_throughput };
        try storage.check(scope);
        if (instance.kms_key_id != null and !instance.storage_encrypted) return scope.refuse("kms_key_id", "it needs storage_encrypted = True", .{});
        try kms_key.check_region(scope, instance, "kms_key_id", instance.kms_key_id);
        try instance.check_parameter_group(scope);
        try instance.check_windows(scope);
        try instance.check_logs(scope);
    }

    fn check_names(instance: DbInstance, scope: Scope) Error!void {
        const username_characters_max: usize = if (instance.engine == .postgres) limits.postgres_master_username_characters_max else limits.mysql_master_username_characters_max;
        try dique.check_name(scope, "master_username", instance.master_username, username_characters_max, "_");
        try check_first_letter(scope, "master_username", instance.master_username);
        const name = instance.db_name orelse return;
        const characters_max: usize = if (instance.engine == .postgres) limits.postgres_db_name_characters_max else limits.mysql_db_name_characters_max;
        try dique.check_name(scope, "db_name", name, characters_max, "_");
        try check_first_letter(scope, "db_name", name);
    }

    fn check_place(instance: DbInstance, scope: Scope) Error!void {
        try checks.check_list_in_vpc(scope, instance, "vpc_security_groups", instance.vpc_security_groups);
        if (instance.publicly_accessible) try instance.check_public(scope);
        const zone = instance.availability_zone orelse return;
        if (instance.multi_az) return scope.refuse("availability_zone", "AWS chooses the zones when multi_az is True", .{});
        const group = scope.resources.get(instance.db_subnet_group);
        if (!group.has_zone(scope, zone)) return scope.refuse("availability_zone", "the subnet group {s} has no subnet in \"{s}\"", .{ group.name, zone });
    }

    /// AWS refuses a public database in a VPC without an internet gateway or without DNS.
    fn check_public(instance: DbInstance, scope: Scope) Error!void {
        try network.check_internet(scope, "publicly_accessible", instance);
        const vpc = scope.resources.get(network.vpc_of(scope.resources, instance));
        if (vpc.enable_dns_support and vpc.enable_dns_hostnames) return;
        return scope.refuse("publicly_accessible", "the VPC {s} needs enable_dns_support and enable_dns_hostnames = True", .{vpc.name});
    }

    fn check_parameter_group(instance: DbInstance, scope: Scope) Error!void {
        const handle = instance.db_parameter_group orelse return;
        try checks.check_same_location(scope, instance, "db_parameter_group", handle);
        const group = scope.resources.get(handle);
        if (is_family_of(group.family, instance.engine, instance.engine_version)) return;
        return scope.refuse("db_parameter_group", "{s} is for {s}, and the database is {t} {s}", .{ group.name, group.family, instance.engine, instance.engine_version });
    }

    fn check_windows(instance: DbInstance, scope: Scope) Error!void {
        const backup = try read_window(scope, "preferred_backup_window", instance.preferred_backup_window, Window.parse_daily, "03:00-04:00");
        const maintenance = try read_window(scope, "preferred_maintenance_window", instance.preferred_maintenance_window, Window.parse_weekly, "sun:05:00-sun:06:00");
        if (backup == null or maintenance == null) return;
        if (backup.?.overlaps(maintenance.?)) return scope.refuse("preferred_maintenance_window", "{s} overlaps preferred_backup_window, {s}", .{ instance.preferred_maintenance_window.?, instance.preferred_backup_window.? });
    }

    fn check_logs(instance: DbInstance, scope: Scope) Error!void {
        const known = log_types.get(instance.engine);
        for (instance.enable_cloudwatch_logs_exports, 0..) |log, index| {
            for (known) |name| {
                if (std.mem.eql(u8, log, name)) break;
            } else return scope.at(.{ .list = "enable_cloudwatch_logs_exports", .index = index }).fail("{t} has no log \"{s}\"", .{ instance.engine, log });
        }
        try scope.check_unique("enable_cloudwatch_logs_exports", instance.enable_cloudwatch_logs_exports);
    }
};

fn read_window(scope: Scope, parameter: []const u8, text: ?[]const u8, parse: *const fn ([]const u8) ?Window, example: []const u8) Error!?Window {
    const present = text orelse return null;
    const window = parse(present) orelse return scope.refuse(parameter, "\"{s}\" is not a window in UTC such as {s}", .{ present, example });
    if (window.minutes < database_window.minutes_min) return scope.refuse(parameter, "{s} has {d} minutes, and AWS needs {d} or more", .{ present, window.minutes, database_window.minutes_min });
    return window;
}

fn check_first_letter(scope: Scope, parameter: []const u8, name: []const u8) Error!void {
    if (!std.ascii.isAlphabetic(name[0])) return scope.refuse(parameter, "\"{s}\" does not start with a letter", .{name});
}

fn hyphenated_name_rule(comptime characters_max: usize) Rule {
    const Name = struct {
        fn is_valid(name: []const u8) bool {
            return is_hyphenated(name, characters_max);
        }
    };
    return .{ .format = .{ .is_valid = Name.is_valid, .description = std.fmt.comptimePrint("a name of 1 to {d} letters, digits and single hyphens, with a letter first and no hyphen last", .{characters_max}) } };
}

fn is_hyphenated(name: []const u8, characters_max: usize) bool {
    if (name.len == 0 or name.len > characters_max or !std.ascii.isAlphabetic(name[0])) return false;
    if (name[name.len - 1] == '-' or std.mem.find(u8, name, "--") != null) return false;
    return text_module.has_only(name, std.ascii.isAlphanumeric, "-");
}

/// Whether the text has numbers with dots between them, and after a hyphen what AWS adds, as in `5.7.44-rds.20240408`.
fn is_version(text: []const u8) bool {
    const numbers, const addition = std.mem.cutScalar(u8, text, '-') orelse return is_dotted_number(text);
    return is_dotted_number(numbers) and addition.len > 0 and text_module.has_only(addition, std.ascii.isAlphanumeric, ".");
}

fn is_dotted_number(text: []const u8) bool {
    var numbers = std.mem.splitScalar(u8, text, '.');
    while (numbers.next()) |number| {
        if (number.len == 0 or !text_module.has_only(number, std.ascii.isDigit, "")) return false;
    }
    return true;
}

fn is_class(text: []const u8) bool {
    return ec2_instance.is_instance_type(std.mem.cutPrefix(u8, text, "db.") orelse return false);
}

/// Whether the text is an engine and its major version, which has one number for PostgreSQL and two for the others.
fn is_family(text: []const u8) bool {
    return for (std.enums.values(Engine)) |engine| {
        const version = std.mem.cutPrefix(u8, text, @tagName(engine)) orelse continue;
        const dots: usize = if (engine == .postgres) 0 else 1;
        break is_dotted_number(version) and std.mem.countScalar(u8, version, '.') == dots;
    } else false;
}

/// Whether the version of the family is the start of the version of the engine: `8.0` for `8.0.39`, and not `1` for `16`.
fn is_family_of(family: []const u8, engine: Engine, version: []const u8) bool {
    const major = std.mem.cutPrefix(u8, family, @tagName(engine)) orelse return false;
    const rest = std.mem.cutPrefix(u8, version, major) orelse return false;
    return rest.len == 0 or !std.ascii.isDigit(rest[0]);
}

test "the names of databases and groups" {
    for ([_][]const u8{ "a", "web", "Web-1", "a" ** 63 }) |name| try std.testing.expect(is_hyphenated(name, 63));
    for ([_][]const u8{ "", "1web", "-web", "web-", "a--b", "a_b", "a.b", "a" ** 64 }) |name| try std.testing.expect(!is_hyphenated(name, 63));
    try std.testing.expect(is_hyphenated("a" ** 255, 255));
    try std.testing.expect(!is_hyphenated("a" ** 256, 255));
}

test "versions, classes and families" {
    for ([_][]const u8{ "16", "16.9", "8.4.4", "5.7.44-RDS.20260624" }) |text| try std.testing.expect(is_version(text));
    for ([_][]const u8{ "", "v16", "16.", ".16", "16..1", "16.x", "16-", "16.9 " }) |text| try std.testing.expect(!is_version(text));
    for ([_][]const u8{ "db.t4g.micro", "db.m7g.large", "db.m6idn.16xlarge" }) |text| try std.testing.expect(is_class(text));
    for ([_][]const u8{ "", "db.", "db.m7g", "m7g.large", "db..large", "db.m7g.Large" }) |text| try std.testing.expect(!is_class(text));
    for ([_][]const u8{ "postgres16", "mysql8.0", "mariadb11.4" }) |text| try std.testing.expect(is_family(text));
    for ([_][]const u8{ "", "postgres", "postgres16.", "postgres16.9", "mysql8", "mysql8.4.4", "oracle-ee-19", "aurora-postgresql16", "16" }) |text| try std.testing.expect(!is_family(text));
}

test "the family of a version" {
    try std.testing.expect(is_family_of("postgres16", .postgres, "16"));
    try std.testing.expect(is_family_of("postgres16", .postgres, "16.9"));
    try std.testing.expect(is_family_of("mysql5.7", .mysql, "5.7.44-RDS.20260624"));
    try std.testing.expect(!is_family_of("postgres1", .postgres, "16.9"));
    try std.testing.expect(!is_family_of("postgres16", .mysql, "16.9"));
    try std.testing.expect(!is_family_of("mysql8.0", .mysql, "8.4.4"));
}
