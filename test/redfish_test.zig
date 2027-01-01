//! The message for each mistake in a resource of Redfish, and what `castor show` prints.
const std = @import("std");
const castor = @import("castor");

const gpa = std.testing.allocator;

fn check(_: ?*anyopaque, _: castor.SecretReference) ?castor.SecretReader.Refusal {
    return null;
}

const service_message = "redfish.service: for parameter ";
const system_message = "redfish.computer_system: for parameter ";
const media_message = "redfish.virtual_media: for parameter ";
const password = "password = encrypted_secret(file = 'bmc.json', names = ['password']), ";
const uuid = "38947555-7742-3448-3784-823347823834";

inline fn service(comptime arguments: []const u8) []const u8 {
    return comptime "redfish.service(username = 'root', " ++ password ++ arguments ++ ")";
}

const bmc = "bmc = " ++ service("name = 'web-1', url = 'https://192.0.2.10'") ++ "\n";

inline fn url(comptime text: []const u8) []const u8 {
    return service("name = 'web-1', url = '" ++ text ++ "'");
}

inline fn system(comptime arguments: []const u8) []const u8 {
    return comptime bmc ++ "redfish.computer_system(service = bmc, " ++ arguments ++ ")";
}

const host = bmc ++ "host = redfish.computer_system(name = 'web-1', service = bmc, serial_number = 'EXAMPLE1')\n";

inline fn media(comptime image: []const u8) []const u8 {
    return comptime host ++ "redfish.virtual_media(system = host, image = '" ++ image ++ "')";
}

fn run(configuration: *castor.Configuration, source: []const u8) !void {
    try configuration.init(gpa, .{ .secret_reader = .{ .context = null, .check = check }, .needs_project = false });
    configuration.run("a.star", source) catch {};
}

fn expect_failures(comptime cases: []const [2][]const u8) !void {
    inline for (cases) |case| {
        var configuration: castor.Configuration = undefined;
        try run(&configuration, case[0]);
        defer configuration.deinit(gpa);
        try std.testing.expectEqualStrings(case[1], configuration.evaluator.failure.message());
    }
}

fn expect_resources(comptime source: []const u8, count: usize) !void {
    var configuration: castor.Configuration = undefined;
    try run(&configuration, source);
    defer configuration.deinit(gpa);
    try std.testing.expectEqualStrings("", configuration.evaluator.failure.message());
    try std.testing.expectEqual(count, configuration.resources.entries.items.len);
}

test "the URL of a BMC" {
    const no_login = service_message ++ "url: a URL cannot have a user name or a password. Use username and password";
    const only_host = service_message ++ "url: it can have only a host and a port, such as https://192.0.2.10. castor adds the path";
    try expect_failures(&.{
        .{ url(""), service_message ++ "url: \"\" is not the URL of a BMC, such as https://192.0.2.10" },
        .{ url("192.0.2.10"), service_message ++ "url: \"192.0.2.10\" is not the URL of a BMC, such as https://192.0.2.10" },
        .{ url("https://root:hunter2@192.0.2.10"), no_login },
        .{ url("root:hunter2@192.0.2.10"), no_login },
        .{ url("https://192.0.2.10/redfish/v1"), only_host },
        .{ url("https://192.0.2.10/?token=hunter2"), only_host },
        .{ url("http://192.0.2.10"), service_message ++ "url: http://192.0.2.10 has no TLS, and castor takes http only for a program on this computer. Use https" },
    });
    try expect_resources(url("http://127.0.0.1:8000"), 1);
}

test "the arguments of a service" {
    try expect_failures(&.{
        .{ service("name = '', url = 'https://a'"), service_message ++ "name: the text is empty" },
        .{ service("name = 'a' * 256, url = 'https://a'"), service_message ++ "name: the text has 256 characters, and the limit is 255" },
        .{ "redfish.service(name = 'a', url = 'https://a', username = 'root', password = 'hunter2')", service_message ++ "password: got str, want Secret" },
        .{ "redfish.service(name = 'a', url = 'https://a', username = 'root')", "redfish.service: missing argument for password" },
        .{ "redfish.service(name = 'a', url = 'https://a', username = 'a:b', " ++ password ++ ")", service_message ++ "username: a user name cannot have a colon, because HTTP ends it there" },
        .{ service("name = 'a', url = 'https://a', certificate = '../a.pem'"), service_message ++ "certificate: \"../a.pem\" is not a path that goes down from the folder of the file, such as certificates/bmc.pem" },
        .{ service("name = 'a', url = 'http://localhost', certificate = 'a.pem'"), service_message ++ "certificate: an http URL has no TLS, so remove it" },
        .{ service("name = 'a', url = 'http://localhost', allow_classical_key_exchange = True"), service_message ++ "allow_classical_key_exchange: an http URL has no TLS, so remove it" },
        .{ bmc ++ service("name = 'web-1', url = 'https://a'"), "redfish.service: a.star:1:22 already declares one with the same name" },
        .{ bmc ++ service("name = 'web-2', url = 'https://192.0.2.10:443/'"), service_message ++ "url: the redfish.service web-1 has the same one" },
    });
}

test "the identity of a host" {
    const second = "\nother = " ++ service("name = 'web-2', url = 'https://192.0.2.11'") ++ "\n";
    try expect_failures(&.{
        .{ system("name = 'web-1'"), "redfish.computer_system: it needs serial_number or uuid, so that castor changes no other host" },
        .{ system("name = 'web-1', serial_number = ''"), system_message ++ "serial_number: the text is empty" },
        .{ system("name = 'web-1', uuid = 'a'"), system_message ++ "uuid: \"a\" is not a UUID such as 38947555-7742-3448-3784-823347823834" },
        .{ system("name = 'web-1', uuid = '00000000-0000-0000-0000-000000000000'"), system_message ++ "uuid: 00000000-0000-0000-0000-000000000000 is what a host without a UUID says" },
        .{ host ++ "redfish.computer_system(name = 'web-2', service = bmc, serial_number = 'example1')", system_message ++ "serial_number: the redfish.computer_system web-1 has the same one" },
        .{ system("name = 'web-1', uuid = '" ++ uuid ++ "'") ++ second ++ "redfish.computer_system(name = 'web-2', service = other, uuid = '" ++ uuid ++ "')", system_message ++ "uuid: the redfish.computer_system web-1 has the same one" },
        .{ host ++ "redfish.computer_system(name = 'web-1', service = bmc, serial_number = 'EXAMPLE2')", "redfish.computer_system: a.star:2:31 already declares one with the same name" },
    });
    // Two manufacturers can use one serial number.
    try expect_resources(host ++ second ++ "redfish.computer_system(name = 'web-2', service = other, serial_number = 'EXAMPLE1')", 4);
}

test "the image of a host" {
    const no_query = media_message ++ "image: a URL cannot have a query or a fragment, because castor and the BMC show it, and it can hold a token";
    try expect_failures(&.{
        .{ media(""), media_message ++ "image: the text is empty" },
        .{ media("https://a"), media_message ++ "image: \"https://a\" is not the URL of a file with http, https or nfs, such as https://images.example.com/web.iso" },
        .{ media("https://root:hunter2@a/b.iso"), media_message ++ "image: a URL cannot have a user name or a password, because castor and the BMC show it" },
        .{ media("https://a/b.iso?token=hunter2"), no_query },
        .{ media("https://a/b.iso") ++ "\nredfish.virtual_media(system = host, image = 'https://a/c.iso')", "redfish.virtual_media: a.star:3:22 already declares one with the same system" },
    });
}

test "the output has the exception for one BMC, and no password" {
    var configuration: castor.Configuration = undefined;
    try run(&configuration, service("name = 'web-1', url = 'https://192.0.2.10', allow_classical_key_exchange = True"));
    defer configuration.deinit(gpa);
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try std.testing.expect(std.mem.find(u8, output.written(), "allow_classical_key_exchange = True") != null);
    try std.testing.expect(std.mem.find(u8, output.written(), "encrypted_secret(file = \"bmc.json\", names = [\"password\"])") != null);
}
