//! What `castor show` prints for files with mistakes. configuration_test.zig has the message of each mistake.
const std = @import("std");
const castor = @import("castor");

const preamble =
    \\production = aws.account(name = "production", id = "222222222222")
    \\virginia = aws.region(account = production, name = "us-east-1")
    \\
;

/// Runs the source after two other lines, and compares all of the output without its first and its last line end.
fn expect_report(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    const whole = try std.mem.concat(gpa, u8, &.{ preamble, source });
    defer gpa.free(whole);
    try std.testing.expectError(error.Failed, configuration.run("a.star", whole));
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var output: std.Io.Writer.Allocating = .init(arena.allocator());
    const report: castor.FailureReport = .{ .failure = &configuration.evaluator.failure, .sources = &.{whole}, .mistake = configuration.mistake() };
    try report.write(arena.allocator(), .plain(&output.writer), 80);
    try std.testing.expectEqualStrings(expected, std.mem.trim(u8, output.written(), "\n"));
}

test "a wrong value has the lines of its call before it" {
    try expect_report(
        \\vpc = aws.vpc(
        \\    name = "web",
        \\    region = virginia,
        \\    tags = {},
        \\    cidr_block = "10.0.0.5/16",
        \\)
    ,
        \\  ✗ 10.0.0.5/16 does not start at the first address of its block
        \\
        \\    a.star:7:18  aws.vpc "web"
        \\
        \\    4 │     name = "web",
        \\    5 │     region = virginia,
        \\    6 │     tags = {},
        \\    7 │     cidr_block = "10.0.0.5/16",
        \\      │                  ^^^^^^^^^^^^^
        \\
        \\    in    cidr_block
    );
}

test "a value inside a record, and one inside a dict" {
    try expect_report(
        \\vpc = aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
        \\aws.security_group(name = "web", vpc = vpc, description = "web", egress = [], ingress = [
        \\    Ingress(ip_protocol = "tcp", from_port = 443, to_port = 443, self = True),
        \\    Ingress(ip_protocol = "tcp", from_port = 443, to_port = 80, self = True),
        \\])
    ,
        \\  ✗ from_port 443 is after to_port 80
        \\
        \\    a.star:6:5  aws.security_group "web"
        \\
        \\    4 │ aws.security_group(name = "web", vpc = vpc, description = "web", egress…
        \\    5 │     Ingress(ip_protocol = "tcp", from_port = 443, to_port = 443, self =…
        \\    6 │     Ingress(ip_protocol = "tcp", from_port = 443, to_port = 80, self = …
        \\      │     ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
        \\
        \\    in    ingress[1]
    );
    try expect_report(
        \\aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16", tags = {"a": "b;"})
    ,
        \\  ✗ "b;" can have only letters, digits, spaces and these characters: _.:/=+-@
        \\
        \\    a.star:3:83  aws.vpc "web"
        \\
        \\    3 │ …eb", region = virginia, cidr_block = "10.0.0.0/16", tags = {"a": "b;"})
        \\      │                                                                   ^^^^
        \\
        \\    in    tags
    );
    try expect_report(
        \\kernel = linux_kernel(config = {
        \\    "CONFIG_WIREGUARD": "y",
        \\    "CONFIG_XFS_FS": "m",
        \\})
    ,
        \\  ✗ CONFIG_XFS_FS = m needs kernel modules, and castor builds none
        \\
        \\    a.star:5:5  linux_kernel
        \\
        \\    3 │ kernel = linux_kernel(config = {
        \\    4 │     "CONFIG_WIREGUARD": "y",
        \\    5 │     "CONFIG_XFS_FS": "m",
        \\      │     ^^^^^^^^^^^^^^^
        \\
        \\    in    config
        \\    help  Use "y" to put the driver into the kernel
    );
}

test "a check can name the field of a record" {
    try expect_report(
        \\vpc = aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
        \\a = aws.subnet(name = "a", vpc = vpc, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\b = aws.subnet(name = "b", vpc = vpc, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1b")
        \\group = aws.security_group(name = "web", vpc = vpc, description = "web", ingress = [], egress = [])
        \\web = aws.load_balancer(
        \\    name = "web", type = "application", scheme = "internal", security_groups = [group],
        \\    subnet_mappings = [SubnetMapping(subnet = a), SubnetMapping(subnet = b)],
        \\)
        \\aws.listener(load_balancer = web, port = 80, protocol = "HTTP", redirect_config = RedirectConfig(
        \\    status_code = "HTTP_301",
        \\    port = "99999",
        \\))
    ,
        \\  ✗ "99999" is not a port from 1 to 65535, or #{port}
        \\
        \\    a.star:13:12  aws.listener
        \\
        \\    11 │ aws.listener(load_balancer = web, port = 80, protocol = "HTTP", redire…
        \\    12 │     status_code = "HTTP_301",
        \\    13 │     port = "99999",
        \\       │            ^^^^^^^
        \\
        \\    in    redirect_config.port
    );
}

test "a value that two conditions have" {
    try expect_report(
        \\github = aws.iam_oidc_provider(name = "github", account = production, url = "https://token.actions.githubusercontent.com")
        \\aws.iam_role(name = "web", account = production, assume_role_policy = [Statement(
        \\    actions = ["sts:AssumeRoleWithWebIdentity"],
        \\    principals = [Principal(oidc_provider = github)],
        \\    conditions = {
        \\        "StringLike": {"token.actions.githubusercontent.com:sub": ["repo:a/b:*"]},
        \\        "StringEquals": {
        \\            "token.actions.githubusercontent.com:sub": ["repo:a/b:*"],
        \\        },
        \\    },
        \\)])
    ,
        \\  ✗ StringEquals takes no wildcard
        \\
        \\    a.star:10:57  aws.iam_role "web"
        \\
        \\     7 │     conditions = {
        \\     8 │         "StringLike": {"token.actions.githubusercontent.com:sub": ["re…
        \\     9 │         "StringEquals": {
        \\    10 │             "token.actions.githubusercontent.com:sub": ["repo:a/b:*"],
        \\       │                                                         ^^^^^^^^^^^^
        \\       │ no token has exactly the value "repo:a/b:*"
        \\
        \\    in    assume_role_policy[0].conditions.StringEquals
        \\    help  Use StringLike for every value of this key, or a complete value
        \\          without a wildcard
    );
}

test "a value that a loop gives has its argument marked" {
    try expect_report(
        \\[aws.vpc(name = "a", region = virginia, cidr_block = block) for block in ["10.0.0.5/16"]]
    ,
        \\  ✗ 10.0.0.5/16 does not start at the first address of its block
        \\
        \\    a.star:3:54  aws.vpc "a"
        \\
        \\    3 │ …", region = virginia, cidr_block = block) for block in ["10.0.0.5/16"]]
        \\      │                                     ^^^^^
        \\
        \\    in    cidr_block
    );
}

test "a mistake of the whole call marks its name" {
    try expect_report(
        \\def add() -> None:
        \\    aws.vpc(name = "a", region = virginia, cidr_block = "10.0.0.0/16")
        \\
        \\add()
        \\add()
    ,
        \\  ✗ The aws.vpc at a.star:4:12 has the same name
        \\
        \\    a.star:4:9  aws.vpc "a"
        \\
        \\    4 │     aws.vpc(name = "a", region = virginia, cidr_block = "10.0.0.0/16")
        \\      │         ^^^
        \\
        \\    add called at a.star:7:4
    );
}

test "the second sentence of a message is the help" {
    try expect_report(
        \\aws.s3_bucket(
        \\    name = "web",
        \\    region = virginia,
        \\    lifecycle_rules = [LifecycleRule(id = "a", expired_object_delete_marker = True)],
        \\)
    ,
        \\  ✗ expired_object_delete_marker has no effect without versioning
        \\
        \\    a.star:6:79  aws.s3_bucket "web"
        \\
        \\    3 │ aws.s3_bucket(
        \\    4 │     name = "web",
        \\    5 │     region = virginia,
        \\    6 │ …rules = [LifecycleRule(id = "a", expired_object_delete_marker = True)],
        \\      │                                                                  ^^^^
        \\
        \\    in    lifecycle_rules[0].expired_object_delete_marker
        \\    help  Set versioning = "Enabled" for the bucket
    );
}

test "a check can write its own headline" {
    try expect_report(
        \\aws.volume(name = "web", region = virginia, availability_zone = "us-east-1a", size = 1, volume_type = "gp2", iops = 3000)
    ,
        \\  ✗ The type gp2 takes no iops
        \\
        \\    a.star:3:117  aws.volume "web"
        \\
        \\    3 │ …bility_zone = "us-east-1a", size = 1, volume_type = "gp2", iops = 3000)
        \\      │                                                                    ^^^^
        \\
        \\    in    iops
    );
}

test "each type error, and their number" {
    try expect_report(
        \\aws.vpc(nme = "a", region = virginia, cidr_block = 5)
    ,
        \\  ✗ Unexpected keyword argument nme
        \\
        \\    a.star:3:9  aws.vpc
        \\
        \\    3 │ aws.vpc(nme = "a", region = virginia, cidr_block = 5)
        \\      │         ^^^
        \\
        \\    help  Did you mean name?
        \\
        \\  ✗ cidr_block has the wrong type
        \\
        \\    a.star:3:52  aws.vpc
        \\
        \\    3 │ aws.vpc(nme = "a", region = virginia, cidr_block = 5)
        \\      │                                                    ^ got int, want str
        \\
        \\  2 type errors
    );
}

test "a syntax error, an unknown name and a text of the file" {
    try expect_report("x = (1 2)",
        \\  ✗ Got int literal, want ')'
        \\
        \\    a.star:3:8
        \\
        \\    3 │ x = (1 2)
        \\      │        ^
    );
    try expect_report("x = virgini",
        \\  ✗ Undefined: virgini
        \\
        \\    a.star:3:5
        \\
        \\    3 │ x = virgini
        \\      │     ^^^^^^^
        \\
        \\    help  Did you mean virginia?
    );
    try expect_report("fail(\"aws.vpc: it is wrong. No help\")",
        \\  ✗ aws.vpc: it is wrong. No help
        \\
        \\    a.star:3:1
        \\
        \\    3 │ fail("aws.vpc: it is wrong. No help")
        \\      │ ^^^^
    );
}

test "a secret in the lines before the wrong value" {
    try expect_report(
        \\def f(password: str, size: int) -> None:
        \\    pass
        \\
        \\f(
        \\    password = """hunter2
        \\hunter3""", # hunter4
        \\    size = "a",
        \\)
    ,
        \\  ✗ size has the wrong type
        \\
        \\    a.star:9:12  f
        \\
        \\    6 │ f(
        \\    7 │     password = """*******
        \\    8 │ *******""", #********
        \\    9 │     size = "*",
        \\      │            ^^^ got str, want int
    );
}

test "a function that keeps no mistake has its argument marked" {
    try expect_report(
        \\x = cidr_subnet(cidr_block = "10.0.0.5/16", prefix_length = 24, index = 0)
    ,
        \\  ✗ 10.0.0.5/16 does not start at the first address of its block
        \\
        \\    a.star:3:30  cidr_subnet
        \\
        \\    3 │ x = cidr_subnet(cidr_block = "10.0.0.5/16", prefix_length = 24, index =…
        \\      │                              ^^^^^^^^^^^^^
        \\
        \\    in    cidr_block
    );
}

test "a wrong argument of cloud_config" {
    try expect_report(
        \\cloud_config(
        \\    package_update = True,
        \\    write_files = [
        \\        cloud_init.WriteFile(path = "/a"),
        \\        cloud_init.WriteFile(path = "etc/b"),
        \\    ],
        \\)
    ,
        \\  ✗ "etc/b" does not start with /
        \\
        \\    a.star:7:37  cloud_config
        \\
        \\    4 │     package_update = True,
        \\    5 │     write_files = [
        \\    6 │         cloud_init.WriteFile(path = "**"),
        \\    7 │         cloud_init.WriteFile(path = "*****"),
        \\      │                                     ^^^^^^^
        \\
        \\    in    write_files[1].path
    );
    // A key of a dict can have the characters that end a path.
    try expect_report(
        \\cloud_config(yum_repos = {"a: b": {"baseurl": "c"}})
    ,
        \\  ✗ The text is not a URL such as https://example.com/a
        \\
        \\    a.star:3:47  cloud_config
        \\
        \\    3 │ cloud_config(yum_repos = {"****": {"*******": "*"}})
        \\      │                                               ^^^
        \\
        \\    in    yum_repos.a: b.baseurl
    );
    // The file gives the name of the module another meaning, so castor does not look into the call.
    try expect_report(
        \\def f(cloud_init: typing.Any) -> typing.Any:
        \\    return cloud_init.Swap(size = "2 GB")
        \\cloud_config(swap = f(cloud_init))
    ,
        \\  ✗ "2 GB" is not a size such as 512M or 2G
        \\
        \\    a.star:5:21  cloud_config
        \\
        \\    5 │ cloud_config(swap = f(cloud_init))
        \\      │                     ^^^^^^^^^^^^^
        \\
        \\    in    swap.size
    );
}

test "a secret in the arguments of cloud_config" {
    try expect_report(
        \\cloud_config(
        \\    apt = cloud_init.Apt(proxy = "http://a:hunter2@b.example.com"),
        \\    bootcmd = ["curl -u a:hunter2 b"],  # hunter2
        \\    user = cloud_init.User(passwd = "hunter2"),
        \\)
    ,
        \\  ✗ passwd holds a secret, and other people can read user data
        \\
        \\    a.star:6:37  cloud_config
        \\
        \\    3 │ cloud_config(
        \\    4 │     apt = cloud_init.Apt(proxy = "******************************"),
        \\    5 │     bootcmd = ["*******************"],  #********
        \\    6 │     user = cloud_init.User(passwd = "*******"),
        \\      │                                     ^^^^^^^^^
        \\
        \\    in    user.passwd
        \\    help  Use ssh_authorized_keys
    );
}

test "a secret in a record of cloud-init outside cloud_config" {
    try expect_report(
        \\apt = cloud_init.Apt(
        \\    proxy = "http://a:hunter2@b",
        \\    primry = [],
        \\)
    ,
        \\  ✗ Unexpected keyword argument primry
        \\
        \\    a.star:5:5  Apt
        \\
        \\    3 │ apt = cloud_init.Apt(
        \\    4 │     proxy = "******************",
        \\    5 │     primry = [],
        \\      │     ^^^^^^
        \\
        \\    help  Did you mean primary?
    );
}

test "parentheses around a list do not count as a step" {
    try expect_report(
        \\cloud_config(salt_minion = cloud_init.SaltMinion(
        \\    conf = {"a": ([[0, float("nan")], 1])},
        \\))
    ,
        \\  ✗ a[0][1] nan is not a finite number
        \\
        \\    a.star:4:24  cloud_config
        \\
        \\    3 │ cloud_config(salt_minion = cloud_init.SaltMinion(
        \\    4 │     conf = {"*": ([[0, float("***")], 1])},
        \\      │                        ^^^^^^^^^^^^
        \\
        \\    in    salt_minion.conf.a[0][1]
    );
    // A comma makes a tuple, and then they count.
    try expect_report(
        \\cloud_config(salt_minion = cloud_init.SaltMinion(
        \\    conf = {"a": ([0, float("nan")],)},
        \\))
    ,
        \\  ✗ a[0][1] nan is not a finite number
        \\
        \\    a.star:4:23  cloud_config
        \\
        \\    3 │ cloud_config(salt_minion = cloud_init.SaltMinion(
        \\    4 │     conf = {"*": ([0, float("***")],)},
        \\      │                       ^^^^^^^^^^^^
        \\
        \\    in    salt_minion.conf.a[0][1]
    );
}

test "a statement has its word for a title, and no name" {
    try expect_report(
        \\load("b.star", "")
    ,
        \\  ✗ empty identifier
        \\
        \\    a.star:3:16  load
        \\
        \\    3 │ load("b.star", "")
        \\      │                ^^
    );
}

test "a function with another name has carets at its wrong value" {
    try expect_report(
        \\make_vpc = aws.vpc
        \\make_vpc(name = "web", region = virginia, cidr_block = "10.0.0.5/16")
    ,
        \\  ✗ 10.0.0.5/16 does not start at the first address of its block
        \\
        \\    a.star:4:56  aws.vpc
        \\
        \\    4 │ make_vpc(name = "web", region = virginia, cidr_block = "10.0.0.5/16")
        \\      │                                                        ^^^^^^^^^^^^^
        \\
        \\    in    cidr_block
    );
}

test "a function with another name has carets at all of an argument with parts" {
    try expect_report(
        \\make = cloud_config
        \\file = "abc"
        \\make(write_files = [cloud_init.WriteFile(path = file), cloud_init.WriteFile(path = "/a", content = "abc")])
    ,
        \\  ✗ "abc" does not start with /
        \\
        \\    a.star:5:20  cloud_config
        \\
        \\    5 │ make(write_files = [cloud_init.WriteFile(path = file), cloud_init.Write…
        \\      │                    ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
        \\
        \\    in    write_files[0].path
    );
}
