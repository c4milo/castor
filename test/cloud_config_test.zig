//! What `cloud_config` writes, and the message for each mistake in its arguments.
const std = @import("std");
const castor = @import("castor");
const mistake_support = @import("mistake_support.zig");

const Case = mistake_support.Case;
const expect_failures = mistake_support.expect_failures;
const expect_success = mistake_support.expect_success;

/// Keeps the text that a file prints.
const Output = struct {
    text: std.ArrayList(u8) = .empty,

    fn write(context: ?*anyopaque, line: []const u8) void {
        const output: *Output = @ptrCast(@alignCast(context.?));
        output.text.appendSlice(std.testing.allocator, line) catch @panic("no memory");
    }
};

/// Runs a file that prints its cloud-config text.
fn expect_output(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var output: Output = .{};
    defer output.text.deinit(gpa);
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .printer = .{ .context = &output, .write = Output.write } });
    defer configuration.deinit(gpa);
    configuration.run("a.star", source) catch {
        std.debug.print("{f}", .{configuration.evaluator.failure});
        return error.TestUnexpectedFailure;
    };
    try std.testing.expectEqualStrings(std.mem.trimEnd(u8, expected, "\n"), std.mem.trimEnd(u8, output.text.items, "\n"));
}

// `cloud-init schema` of version 26.2 accepts cloud_config_all.yaml.
test "each argument goes under the key of cloud-init" {
    try expect_output(@embedFile("cloud_config_all.star"), @embedFile("cloud_config_all.yaml"));
}

test "None is the same as no argument" {
    try expect_output("print(cloud_config(hostname = None, password = None, users = [cloud_init.User(name = \"a\", passwd = None)]))",
        \\#cloud-config
        \\{"users":[{"name":"a"}]}
    );
    try expect_output("print(cloud_config())", "#cloud-config\n{}");
}

test "a dict without a type keeps each value" {
    try expect_output(
        \\print(cloud_config(
        \\    salt_minion = cloud_init.SaltMinion(conf = {
        \\        "none": None, "whole": 1.0, "small": 1e-7, "large": -1e20, "int": -9223372036854775808,
        \\        "tuple": (True, False), "empty": [{}, []], "text": "yes", "\"é\n": "\u2028",
        \\    }),
        \\    lxd = cloud_init.Lxd(preseed = "MIME-Version: 1"),
        \\))
    ,
        \\#cloud-config
        \\{"lxd":{"preseed":"MIME\u002dVersion: 1"},"salt_minion":{"conf":{"none":null,"whole":1.0,"small":0.0000001,"large":-100000000000000000000.0,"int":-9223372036854775808,"tuple":[true,false],"empty":[{},[]],"text":"yes","\"é\n":"\u2028"}}}
    );
}

test "the text can go to an instance" {
    try expect_success("aws.instance(name = \"b\", subnet = subnet, image_id = \"ami-0123456789abcdef0\", instance_type = \"m7a.large\", security_groups = [group], user_data = cloud_config(hostname = \"b\"))");
}

test "a file can name the types" {
    try expect_success(
        \\def user(name: str, shell: str) -> cloud_init.User:
        \\    return cloud_init.User(name = name, shell = shell)
        \\
        \\def file(path: str, encoding: cloud_init.WriteFileEncoding) -> cloud_init.WriteFile:
        \\    return cloud_init.WriteFile(path = path, content = "YQ==", encoding = encoding)
        \\
        \\cloud_config(users = [user("a", "/bin/sh")], write_files = [file("/a", "b64")])
    );
}

test "a value of the wrong type is a mistake" {
    try expect_failures(&[_]Case{
        .{ "cloud_config(hostnme = \"a\")", "cloud_config: unexpected keyword argument hostnme (did you mean hostname?)" },
        .{ "cloud_config(hostname = 1)", "cloud_config: for parameter hostname: got int, want str | None" },
        .{ "cloud_config(write_files = [cloud_init.WriteFile(content = \"a\")])", "WriteFile: missing argument for path" },
        .{ "cloud_config(resize_rootfs = \"no\")", "\"no\" is not a cloud_init.ResizeRootfs, want \"noblock\"" },
    });
}

/// The advice for a user without a password.
const user_advice = "it holds a secret, and other people can read user data. Use ssh_authorized_keys";

test "castor refuses secrets" {
    try expect_failures(&[_]Case{
        .{ "cloud_config(password = \"a\")", "cloud_config: for parameter password: " ++ user_advice },
        .{ "cloud_config(users = [\"default\", cloud_init.User(name = \"a\", hashed_passwd = \"b\")])", "cloud_config: for parameter users[1].hashed_passwd: " ++ user_advice },
        .{ "cloud_config(user = cloud_init.User(name = \"a\", passwd = \"b\"))", "cloud_config: for parameter user.passwd: " ++ user_advice },
        .{ "cloud_config(landscape = cloud_init.Landscape(client = {\"computer_title\": \"a\", \"account_name\": \"b\", \"registration_key\": \"c\"}))", "cloud_config: for parameter landscape.client.registration_key: it holds a secret, and other people can read user data. Register the server with a command in runcmd that gets the key from a secret store" },
        .{ "cloud_config(yum_repos = {\"a\": {\"baseurl\": \"https://a\", \"password\": \"b\"}})", "cloud_config: for parameter yum_repos.a.password: it holds a secret, and other people can read user data. Write the file of the repository with a command in runcmd that gets the password from a secret store" },
        .{ "cloud_config(chef = cloud_init.Chef(validation_cert = \"a\"))", "cloud_config: for parameter chef.validation_cert: it can be only \"system\", for a key that the image has. Any other text is a private key, and other people can read user data" },
        .{ "cloud_config(wireguard = cloud_init.Wireguard(interfaces = [cloud_init.WireguardInterface(name = \"a\", config_path = \"/a\", content = \"[Interface]\\r\\n privatekey= b\")]))", "cloud_config: for parameter wireguard.interfaces[0].content: PrivateKey is a secret, and other people can read user data. Set it with a PostUp command that reads the key from a file of the instance" },
        .{ "cloud_config(wireguard = cloud_init.Wireguard(interfaces = [cloud_init.WireguardInterface(name = \"a\", config_path = \"/a\", content = \"PresharedKey = b\")]))", "cloud_config: for parameter wireguard.interfaces[0].content: PresharedKey is a secret, and other people can read user data. Set it with a PostUp command that reads the key from a file of the instance" },
    });
}

test "castor names what replaces a deprecated key" {
    try expect_failures(&[_]Case{
        .{ "cloud_config(apt_update = True)", "cloud_config: for parameter apt_update: cloud-init deprecated it in version 22.2. Use package_update" },
        .{ "cloud_config(system_info = {})", "cloud_config: for parameter system_info: cloud-init deprecated it in user data in version 24.2. Set it in the image" },
        .{ "cloud_config(ansible = cloud_init.Ansible(pull = [cloud_init.AnsiblePull(url = \"a\", playbook_names = [], playbook_name = \"b\")]))", "cloud_config: for parameter ansible.pull[0].playbook_name: cloud-init deprecated it in version 25.2. Use playbook_names" },
    });
}

test "castor checks what the schema says beyond the type" {
    try expect_failures(&[_]Case{
        .{ "cloud_config(runcmd = [])", "cloud_config: for parameter runcmd: the list is empty, and it needs one element or more" },
        .{ "cloud_config(packages = [[\"a\"]])", "cloud_config: for parameter packages[0]: the number of elements is 1, and it must be 2" },
        .{ "cloud_config(mounts = [[]])", "cloud_config: for parameter mounts[0]: the number of elements is 0, and it must be from 1 to 6" },
        .{ "cloud_config(mounts = [[\"a\"] * 1001])", "cloud_config: for parameter mounts[0]: 1001 elements are more than 1000" },
        .{ "cloud_config(yum_repos = {\"a\": {\"baseurl\": \"ana:b@c\"}})", "cloud_config: for parameter yum_repos.a.baseurl: the text is not a URL such as https://example.com/a" },
        .{ "cloud_config(yum_repos = {\"a\": {\"baseurl\": \"https://a\", \"PASSWORD\": \"b\"}})", "cloud_config: for parameter yum_repos.a.PASSWORD: it holds a secret, and other people can read user data. Write the file of the repository with a command in runcmd that gets the password from a secret store" },
        .{ "cloud_config(yum_repos = {})", "cloud_config: for parameter yum_repos: the dict is empty" },
        .{ "cloud_config(device_aliases = {str(i): \"a\" for i in range(1001)})", "cloud_config: for parameter device_aliases: 1001 entries are more than 1000" },
        .{ "cloud_config(ssh_key_console_blacklist = [\"a\", \"b\", \"a\"])", "cloud_config: for parameter ssh_key_console_blacklist[2]: the list has \"a\" already" },
        .{ "cloud_config(power_state = cloud_init.PowerState(mode = \"halt\", delay = -1))", "cloud_config: for parameter power_state.delay: -1 is less than 0" },
        .{ "cloud_config(reporting = {\"a\": cloud_init.ReportingWebhook(type = \"webhook\", endpoint = \"https://a\", timeout = -0.5)})", "cloud_config: for parameter reporting.a.timeout: -0.5 is less than 0" },
        .{ "cloud_config(reporting = {\"a\": cloud_init.ReportingWebhook(type = \"webhook\", endpoint = \"https://a\", timeout = float(\"inf\"))})", "cloud_config: for parameter reporting.a.timeout: inf is not a finite number" },
        .{ "cloud_config(reporting = {\"\": cloud_init.ReportingPrint(type = \"print\")})", "cloud_config: for parameter reporting: the key \"\" is not a name" },
        .{ "cloud_config(phone_home = cloud_init.PhoneHome(url = \"example.com\"))", "cloud_config: for parameter phone_home.url: the text is not a URL such as https://example.com/a" },
        .{ "cloud_config(swap = cloud_init.Swap(size = \"2 GB\"))", "cloud_config: for parameter swap.size: \"2 GB\" is not a size such as 512M or 2G" },
        .{ "cloud_config(users = [cloud_init.User(name = \"a\", expiredate = \"2027-02-30\")])", "cloud_config: for parameter users[0].expiredate: \"2027-02-30\" is not a date such as 2027-01-31" },
        .{ "cloud_config(ca_certs = cloud_init.CaCerts())", "cloud_config: for parameter ca_certs: give at least 1 argument" },
        .{ "cloud_config(users = [cloud_init.User()])", "cloud_config: for parameter users[0]: it needs name or snapuser" },
        .{ "cloud_config(user = cloud_init.User(name = \"a\", snapuser = \"b\"))", "cloud_config: for parameter user: it can have only name or snapuser, and not both" },
        .{ "cloud_config(hostname = \"é\"[:1])", "cloud_config: for parameter hostname: the text is not UTF-8" },
    });
}

test "castor checks the settings that the schema knows in a dict" {
    const client = "cloud_config(landscape = cloud_init.Landscape(client = {\"computer_title\": \"a\", \"account_name\": \"b\"";
    try expect_failures(&[_]Case{
        .{ "cloud_config(autoinstall = {})", "cloud_config: for parameter autoinstall: it needs the key version" },
        .{ "cloud_config(autoinstall = {\"version\": \"1\"})", "cloud_config: for parameter autoinstall.version: got a str, and it takes an int" },
        .{ "cloud_config(autoinstall = {\"version\": [1]})", "cloud_config: for parameter autoinstall.version: got a list, and it takes an int" },
        .{ "cloud_config(yum_repos = {\"a|b\": {\"baseurl\": \"https://a\"}})", "cloud_config: for parameter yum_repos: the key \"a|b\" is not an ID of letters, digits and characters such as - and _" },
        .{ "cloud_config(ubuntu_pro = cloud_init.UbuntuPro(config = {\"http_proxy\": 1}))", "cloud_config: for parameter ubuntu_pro.config.http_proxy: got an int, and it takes a str or None" },
        .{ client ++ ", \"log_level\": \"trace\"}))", "cloud_config: for parameter landscape.client.log_level: \"trace\" is not one of: debug, info, warning, error, critical" },
        .{ client ++ ", \"tags\": \"a b\"}))", "cloud_config: for parameter landscape.client.tags: \"a b\" is not a list of tags such as web,east. A tag has letters, digits, hyphens and underscores" },
        .{ "cloud_config(yum_repos = {\"a\": {\"name\": \"b\"}})", "cloud_config: for parameter yum_repos.a: it needs one of these keys: baseurl, metalink, mirrorlist" },
        .{ "cloud_config(yum_repos = {\"a\": {\"baseurl\": \"https://a\", \"enabled\": 1}})", "cloud_config: for parameter yum_repos.a.enabled: got an int, and it takes a bool" },
        .{ "cloud_config(yum_repos = {\"a\": {\"baseurl\": \"https://a\", \"b-c\": 1}})", "cloud_config: for parameter yum_repos.a: the key \"b-c\" is not a name of letters, digits and underscores" },
        .{ "cloud_config(zypper = cloud_init.Zypper(repos = [{\"id\": \"a\"}]))", "cloud_config: for parameter zypper.repos[0]: it needs the key baseurl" },
    });
}

test "a dict without a type has only values of JSON" {
    const minion = "cloud_config(salt_minion = cloud_init.SaltMinion(conf = {\"a\": ";
    const place = "cloud_config: for parameter salt_minion.conf.a: ";
    try expect_success(minion ++ "[" ** 31 ++ "]" ** 31 ++ "}))");
    try expect_success("cloud_config(salt_minion = cloud_init.SaltMinion(conf = {\"é\" * 1022: 1}))");
    try expect_failures(&[_]Case{
        .{ minion ++ "[" ** 32 ++ "1" ++ "]" ** 32 ++ "}))", "cloud_config: for parameter salt_minion.conf.a" ++ "[0]" ** 32 ++ ": the value is more than 32 levels deep" },
        .{ minion ++ "1 << 63}))", place ++ "the integer needs more than 64 bits" },
        .{ minion ++ "float(\"nan\")}))", place ++ "nan is not a finite number" },
        .{ minion ++ "b\"a\"}))", place ++ "the value has the type bytes, and it can be only None, a bool, an int, a float, a str, a list, a tuple or a dict" },
        .{ minion ++ "cloud_init.User(name = \"b\")}))", place ++ "the value has the type cloud_init.User, and it can be only None, a bool, an int, a float, a str, a list, a tuple or a dict" },
        .{ minion ++ "{1: 2}}))", place ++ "a key has the type int, and it can be only a str" },
        .{ minion ++ "{\"é\"[:1]: 2}}))", place ++ "a key is not UTF-8" },
        .{ minion ++ "[\"é\"[:1]]}))", "cloud_config: for parameter salt_minion.conf.a[0]: the text is not UTF-8" },
        .{ minion ++ "[0] * 1001}))", place ++ "1001 elements are more than 1000" },
        .{ minion ++ "{\"é\" * 1023: 1}}))", place ++ "a key has more than 1022 characters in the file" },
        .{ minion ++ "{\"\\n\" * 512: 1}}))", place ++ "a key has more than 1022 characters in the file" },
    });
}

test "castor finds the mistakes that the schema allows" {
    const file = "cloud_config(write_files = [cloud_init.WriteFile(path = \"/a\", ";
    try expect_failures(&[_]Case{
        .{ "cloud_config(write_files = [cloud_init.WriteFile(path = \"etc/a\")])", "cloud_config: for parameter write_files[0].path: \"etc/a\" does not start with /" },
        .{ file ++ "permissions = \"0888\")])", "cloud_config: for parameter write_files[0].permissions: \"0888\" is not an octal number such as \"0644\"" },
        .{ file ++ "encoding = \"gz\")])", "cloud_config: for parameter write_files[0].encoding: gzip gives binary data, which a text cannot hold. Use gz+b64" },
        .{ file ++ "encoding = \"gz+b64\", content = \"a\")])", "cloud_config: for parameter write_files[0].content: the text is not base64. Encode it, or leave out encoding for plain text" },
        .{ "cloud_config(random_seed = cloud_init.RandomSeed(encoding = \"gzip\"))", "cloud_config: for parameter random_seed.encoding: gzip gives binary data, which a text cannot hold. Use b64" },
        .{ "cloud_config(random_seed = cloud_init.RandomSeed(encoding = \"base64\", data = \"a\"))", "cloud_config: for parameter random_seed.data: the text is not base64. Encode it, or leave out encoding for plain text" },
        .{ "cloud_config(cloud_init_modules = [\"ssh\", []])", "cloud_config: for parameter cloud_init_modules[1]: the list needs the name of a module" },
        .{ "cloud_config(cloud_config_modules = [[\"shh\"]])", "cloud_config: for parameter cloud_config_modules[0][0]: \"shh\" is not a module of cloud-init" },
        .{ "cloud_config(cloud_final_modules = [[\"ssh\", \"daily\"]])", "cloud_config: for parameter cloud_final_modules[0][1]: \"daily\" is not a frequency: always, once or once-per-instance" },
    });
}

test "a value that repeats a long value counts as steps" {
    // The checks would read 100 million elements.
    try expect_step_limit(10_000, "[[[[1] * 100] * 100] * 100] * 100");
    // 10,000 dicts take fewer steps than this limit, and the bytes of their keys take more.
    try expect_step_limit(100_000, "[[{\"k\" * 1000: 1}] * 100] * 100");
}

fn expect_step_limit(steps_max: u64, comptime value: []const u8) !void {
    const gpa = std.testing.allocator;
    const source = "cloud_config(salt_minion = cloud_init.SaltMinion(conf = {\"a\": " ++ value ++ "}))\n";
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .steps_max = steps_max });
    defer configuration.deinit(gpa);
    try std.testing.expectError(error.Failed, configuration.run("a.star", source));
    try std.testing.expectEqual(.step_limit, configuration.evaluator.failure.kind);
}
