//! The message for each mistake in a database of RDS, its groups, or a secret.
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const zone_b = "zone_b = aws_subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1b')\n";
const subnets = zone_b ++ "subnets = aws_db_subnet_group(name = 'a', description = 'a', subnets = [subnet, zone_b])\n";
const mysql = subnets ++ "aws_db_instance(name = 'x', engine = 'mysql', engine_version = '8.4.4', db_instance_class = 'db.m7g.large', allocated_storage = 20, db_subnet_group = subnets, ";
const key_id = "1234abcd-12ab-34cd-56ef-1234567890ab";

/// A call with every argument that a database needs, except `allocated_storage`, which `arguments` must have.
fn database(comptime arguments: []const u8) []const u8 {
    return subnets ++ "aws_db_instance(name = 'x', engine = 'postgres', engine_version = '16.9', db_instance_class = 'db.m7g.large', db_subnet_group = subnets, vpc_security_groups = [group], master_username = 'owner', " ++ arguments ++ ")";
}

fn refused(comptime arguments: []const u8, comptime message: []const u8) support.Case {
    return .{ database(arguments), "aws_db_instance: " ++ message };
}

test "subnet groups" {
    const start = "aws_db_subnet_group(name = 'x', description = 'x', subnets = ";
    try expect_failures(&.{
        .{ start ++ "[])", "aws_db_subnet_group: for parameter subnets: the group needs subnets in two availability zones" },
        .{ start ++ "[subnet])", "aws_db_subnet_group: for parameter subnets: all of them are in us-east-1a, and AWS needs two availability zones" },
        .{ start ++ "[subnet, subnet])", "aws_db_subnet_group: for parameter subnets[1]: the list has it already" },
        .{ start ++ "[subnet, aws_subnet(name = 'c', vpc = other_vpc, cidr_block = '10.1.0.0/24', availability_zone = 'us-east-1b')])", "aws_db_subnet_group: for parameter subnets[1]: c is in the VPC b, and not in a" },
        .{ zone_b ++ "aws_db_subnet_group(name = 'Default', description = 'x', subnets = [subnet, zone_b])", "aws_db_subnet_group: for parameter name: AWS keeps the name default" },
        .{ zone_b ++ "aws_db_subnet_group(name = '1', description = 'x', subnets = [subnet, zone_b])", "aws_db_subnet_group: for parameter name: \"1\" does not start with a letter" },
        .{ zone_b ++ "aws_db_subnet_group(name = 'x', description = '', subnets = [subnet, zone_b])", "aws_db_subnet_group: for parameter description: the text is empty" },
        .{ subnets ++ "aws_db_subnet_group(name = 'A', description = 'x', subnets = [subnet, zone_b])", "aws_db_subnet_group: a.star:23:30 already declares one with the same name. AWS ignores case" },
    });
}

test "parameter groups" {
    try expect_failures(&.{
        .{ "aws_db_parameter_group(name = 'a.b', region = virginia, family = 'postgres16', description = 'x')", "aws_db_parameter_group: for parameter name: \"a.b\" is not a name of 1 to 255 letters, digits and single hyphens, with a letter first and no hyphen last" },
        .{ "aws_db_parameter_group(name = 'x', region = virginia, family = 'postgres', description = 'x')", "aws_db_parameter_group: for parameter family: \"postgres\" is not a family of postgres, mysql or mariadb, such as postgres16 or mysql8.4" },
        .{ "aws_db_parameter_group(name = 'x', region = virginia, family = 'postgres16', description = 'x', parameters = {'a b': '1'})", "aws_db_parameter_group: for parameter parameters: \"a b\" can have only ASCII letters, digits and these characters: _.-" },
        .{ "aws_db_parameter_group(name = 'x', region = virginia, family = 'postgres16', description = 'x', parameters = {'a': '\\n'})", "aws_db_parameter_group: for parameter parameters: the text has a control character, or is not UTF-8" },
    });
    try expect_success("aws_db_parameter_group(name = 'x', region = virginia, family = 'postgres16', description = 'x', parameters = {'rds.force_ssl': '1', 'search_path': ''})");
}

test "the names and the place of a database" {
    try expect_failures(&.{
        refused("allocated_storage = 20, db_name = '1a'", "for parameter db_name: \"1a\" does not start with a letter"),
        refused("allocated_storage = 20, db_name = 'a-b'", "for parameter db_name: \"a-b\" can have only ASCII letters, digits and these characters: _"),
        refused("allocated_storage = 20, db_name = 'a' * 64", "for parameter db_name: the text has 64 characters, and the limit is 63"),
        refused("allocated_storage = 20, port = 1149", "for parameter port: 1149 is not between 1150 and 65535"),
        refused("allocated_storage = 20, availability_zone = 'us-east-1c'", "for parameter availability_zone: the subnet group a has no subnet in \"us-east-1c\""),
        refused("allocated_storage = 20, availability_zone = 'us-east-1a', multi_az = True", "for parameter availability_zone: AWS chooses the zones when multi_az is True"),
        refused("allocated_storage = 20, kms_key_id = 'a'", "for parameter kms_key_id: \"a\" is not the ID, the ARN or the alias of a KMS key, such as alias/database"),
        refused("allocated_storage = 20, kms_key_id = '" ++ key_id ++ "', storage_encrypted = False", "for parameter kms_key_id: it needs storage_encrypted = True"),
        refused("allocated_storage = 20, kms_key_id = 'arn:aws:kms:eu-west-1:222222222222:key/" ++ key_id ++ "'", "for parameter kms_key_id: the key is in eu-west-1, and not in us-east-1"),
        refused("allocated_storage = 20, master_user_password = 'a'", "unexpected keyword argument master_user_password"),
        .{ comptime database("allocated_storage = 20") ++ "\naws_db_instance(name = 'X', engine = 'mysql', engine_version = '8.4.4', db_instance_class = 'db.m7g.large', allocated_storage = 20, db_subnet_group = subnets, vpc_security_groups = [group], master_username = 'owner')", "aws_db_instance: a.star:24:16 already declares one with the same name. AWS ignores case" },
        .{ mysql ++ "vpc_security_groups = [], master_username = 'owner')", "aws_db_instance: for parameter vpc_security_groups: the database needs a security group" },
        .{ mysql ++ "vpc_security_groups = [other_group], master_username = 'owner')", "aws_db_instance: for parameter vpc_security_groups[0]: b is in the VPC b, and not in a" },
        .{ mysql ++ "vpc_security_groups = [group], master_username = '1')", "aws_db_instance: for parameter master_username: \"1\" does not start with a letter" },
        .{ mysql ++ "vpc_security_groups = [group], master_username = 'a' * 17)", "aws_db_instance: for parameter master_username: the text has 17 characters, and the limit is 16" },
    });
    try expect_success(database("allocated_storage = 20, db_name = 'a' * 63, port = 1150, availability_zone = 'us-east-1b'"));
    try expect_success(mysql ++ "vpc_security_groups = [group], master_username = 'owner', db_name = 'a' * 64)");
}

test "a public database needs an internet gateway and DNS" {
    const start = "far = aws_vpc(name = 'far', region = virginia, cidr_block = '10.2.0.0/16', enable_dns_hostnames = True)\n" ++
        "far_group = aws_security_group(name = 'far', vpc = far, description = 'far', ingress = [], egress = [])\n" ++
        "far_subnets = [aws_subnet(name = z, vpc = far, cidr_block = b, availability_zone = z) for z, b in [('us-east-1a', '10.2.0.0/24'), ('us-east-1b', '10.2.1.0/24')]]\n";
    const call = "aws_db_instance(name = 'x', engine = 'mysql', engine_version = '8.4.4', db_instance_class = 'db.m7g.large', allocated_storage = 20, db_subnet_group = aws_db_subnet_group(name = 'x', description = 'x', subnets = far_subnets), vpc_security_groups = [far_group], master_username = 'owner', publicly_accessible = ";
    const attachment = "aws_vpc_gateway_attachment(vpc = far, internet_gateway = aws_internet_gateway(name = 'far', region = virginia))\n";
    try expect_failures(&.{
        .{ start ++ call ++ "True)", "aws_db_instance: for parameter publicly_accessible: the VPC far needs an earlier call of aws_vpc_gateway_attachment with an internet_gateway" },
        refused("allocated_storage = 20, publicly_accessible = True", "for parameter publicly_accessible: the VPC a needs enable_dns_support and enable_dns_hostnames = True"),
    });
    try expect_success(start ++ call ++ "False)");
    try expect_success(start ++ attachment ++ call ++ "True)");
}

test "the storage of a database" {
    try expect_failures(&.{
        refused("allocated_storage = 19", "for parameter allocated_storage: 19 is not between 20 and 65536"),
        refused("allocated_storage = 99, storage_type = 'io2', iops = 1000", "for parameter allocated_storage: 99 is not between 100 and 65536"),
        refused("allocated_storage = 101, max_allocated_storage = 111", "for parameter max_allocated_storage: 111 is less than 112, which is 10% more than allocated_storage"),
        refused("allocated_storage = 100, max_allocated_storage = 65537", "for parameter max_allocated_storage: 65537 is more than 65536"),
        refused("allocated_storage = 100, storage_type = 'gp2', iops = 1000", "for parameter iops: the type gp2 does not take it"),
        refused("allocated_storage = 100, storage_type = 'io1'", "missing argument for iops, which the type io1 needs"),
        refused("allocated_storage = 100, storage_type = 'io1', iops = 5001", "for parameter iops: 5001 is more than 5000, the most for 100 GiB of io1"),
        refused("allocated_storage = 2001, storage_type = 'io2', iops = 1000", "for parameter iops: 1000 is less than 1001, the least for 2001 GiB of io2"),
        refused("allocated_storage = 100, max_allocated_storage = 2001, storage_type = 'io1', iops = 1000", "for parameter iops: 1000 is less than 1001, the least for 2001 GiB of io1"),
        refused("allocated_storage = 399, iops = 12000", "for parameter iops: gp3 takes it only from 400 GiB, and the database has 399"),
        refused("allocated_storage = 399, storage_throughput = 500", "for parameter storage_throughput: gp3 takes it only from 400 GiB, and the database has 399"),
        refused("allocated_storage = 400, iops = 11999", "for parameter iops: 11999 is not between 12000 and 64000"),
        refused("allocated_storage = 400, storage_throughput = 3001", "for parameter storage_throughput: 3001 needs an iops of 12004 or more, and the database has 12000"),
        refused("allocated_storage = 400, storage_type = 'io2', iops = 1000, storage_throughput = 500", "for parameter storage_throughput: only the type gp3 takes it"),
    });
    try support.expect_parts(comptime database("allocated_storage = 399, iops = 12000"), .{ .headline = "gp3 takes iops only from 400 GiB, and the database has 399 GiB" });
    try support.expect_parts(comptime database("allocated_storage = 400, storage_type = 'io2', iops = 1000, storage_throughput = 500"), .{ .headline = "Only the type gp3 takes storage_throughput" });
    for ([_][]const u8{
        database("allocated_storage = 20, max_allocated_storage = 22"),
        database("allocated_storage = 400, iops = 16000, storage_throughput = 4000"),
        database("allocated_storage = 400, storage_throughput = 3000"),
        database("allocated_storage = 100, storage_type = 'io1', iops = 5000"),
        database("allocated_storage = 2000, storage_type = 'io2', iops = 1000"),
    }) |source| try expect_success(source);
}

test "the parameter group, the windows and the logs of a database" {
    const old = "old = aws_db_parameter_group(name = 'old', region = virginia, family = 'postgres15', description = 'x')\n";
    const far = "far = aws_db_parameter_group(name = 'far', region = ireland, family = 'postgres16', description = 'x')\n";
    try expect_failures(&.{
        .{ old ++ comptime database("allocated_storage = 20, db_parameter_group = old"), "aws_db_instance: for parameter db_parameter_group: old is for postgres15, and the database is postgres 16.9" },
        .{ far ++ comptime database("allocated_storage = 20, db_parameter_group = far"), "aws_db_instance: for parameter db_parameter_group: far is in another account or region" },
        refused("allocated_storage = 20, preferred_backup_window = '3-4'", "for parameter preferred_backup_window: \"3-4\" is not a window in UTC such as 03:00-04:00"),
        refused("allocated_storage = 20, preferred_backup_window = '03:00-03:29'", "for parameter preferred_backup_window: 03:00-03:29 has 29 minutes, and AWS needs 30 or more"),
        refused("allocated_storage = 20, preferred_maintenance_window = '03:00-04:00'", "for parameter preferred_maintenance_window: \"03:00-04:00\" is not a window in UTC such as sun:05:00-sun:06:00"),
        refused("allocated_storage = 20, preferred_backup_window = '03:00-04:00', preferred_maintenance_window = 'sun:03:30-sun:04:30'", "for parameter preferred_maintenance_window: sun:03:30-sun:04:30 overlaps preferred_backup_window, 03:00-04:00"),
        refused("allocated_storage = 20, backup_retention_period = 36", "for parameter backup_retention_period: 36 is not between 0 and 35"),
        refused("allocated_storage = 20, enable_cloudwatch_logs_exports = ['slowquery']", "for parameter enable_cloudwatch_logs_exports[0]: postgres has no log \"slowquery\""),
        refused("allocated_storage = 20, enable_cloudwatch_logs_exports = ['upgrade', 'upgrade']", "for parameter enable_cloudwatch_logs_exports[1]: the list has it already"),
    });
    try expect_success(database("allocated_storage = 20, preferred_backup_window = '03:00-03:30', preferred_maintenance_window = 'sun:03:30-sun:04:00', enable_cloudwatch_logs_exports = ['postgresql', 'upgrade']"));
}

test "secrets" {
    try expect_failures(&.{
        .{ "aws_secrets_manager_secret(name = 'a b', region = virginia)", "aws_secrets_manager_secret: for parameter name: \"a b\" can have only ASCII letters, digits and these characters: /_+=.@-" },
        .{ "aws_secrets_manager_secret(name = 'a' * 513, region = virginia)", "aws_secrets_manager_secret: for parameter name: the text has 513 characters, and the limit is 512" },
        .{ "aws_secrets_manager_secret(name = 'a', region = virginia, description = 'a' * 2049)", "aws_secrets_manager_secret: for parameter description: the text has 2049 characters, and the limit is 2048" },
        .{ "aws_secrets_manager_secret(name = 'a', region = virginia, secret_string = 'a')", "aws_secrets_manager_secret: for parameter secret_string: got str, want Secret | None" },
        .{ "[aws_secrets_manager_secret(name = 'a', region = virginia) for i in range(2)]", "aws_secrets_manager_secret: a.star:22:28 already declares one with the same name" },
    });
    // The names of secrets are the same only in the same case.
    try expect_success("[aws_secrets_manager_secret(name = name, region = virginia, kms_key_id = 'alias/a') for name in ['web/key', 'Web/key']]");
}
