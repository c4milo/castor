//! The first program of a system that castor installs. It mounts the file systems of Linux that most programs need, and then
//! becomes the entrypoint of the image. So the entrypoint is process 1, as in a container.
const std = @import("std");

const linux = std.os.linux;

/// src/boot/initramfs.zig writes it: the entrypoint and its arguments, each with a zero byte after it.
const entrypoint_path = "/.castor/entrypoint";

/// The arguments of one program can have this many bytes, because castor keeps them in the documents of an image.
const entrypoint_bytes_max = 64 << 10;
const arguments_max = 1000;

const environment = [_:null]?[*:0]const u8{
    "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
    "HOME=/",
    "TERM=linux",
};

pub fn main() noreturn {
    const common_flags = linux.MS.NOSUID | linux.MS.NOEXEC;
    mount("proc", "/proc", common_flags | linux.MS.NODEV);
    mount("sysfs", "/sys", common_flags | linux.MS.NODEV);
    mount("devtmpfs", "/dev", common_flags);
    open_standard_files();
    run_entrypoint();
    // Linux stops when its first program ends. The option `panic=` of the command line says whether it starts again.
    linux.exit(1);
}

fn mount(file_system: [*:0]const u8, path: [*:0]const u8, flags: u32) void {
    const err = linux.errno(linux.mount(file_system, path, file_system, flags, 0));
    if (err == .NODEV) return std.debug.print("castor: cannot mount {s}: the kernel has no {s}\n", .{ path, file_system });
    // Linux can mount /dev itself.
    if (err != .SUCCESS and err != .BUSY) std.debug.print("castor: cannot mount {s}: {t}\n", .{ path, err });
}

/// Opens /dev/null as each standard file that is not open, as when Linux has no console. Without this, a file that the
/// entrypoint opens would get the number of its standard output.
fn open_standard_files() void {
    while (true) {
        const file = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
        if (linux.errno(file) != .SUCCESS) return;
        if (file > 2) return std.debug.assert(linux.close(@intCast(file)) == 0);
    }
}

/// Returns only when Linux cannot run the entrypoint.
fn run_entrypoint() void {
    var bytes: [entrypoint_bytes_max]u8 = undefined;
    const file = linux.open(entrypoint_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(file) != .SUCCESS) return refuse(entrypoint_path, file);
    const length = linux.read(@intCast(file), &bytes, bytes.len);
    if (linux.errno(length) != .SUCCESS) return refuse(entrypoint_path, length);
    var arguments: [arguments_max:null]?[*:0]const u8 = @splat(null);
    var rest: []const u8 = bytes[0..length];
    for (&arguments) |*argument| {
        const end = std.mem.findScalar(u8, rest, 0) orelse break;
        argument.* = rest[0..end :0];
        rest = rest[end + 1 ..];
    }
    const program = arguments[0] orelse return;
    refuse(program, linux.execve(program, &arguments, &environment));
}

fn refuse(path: [*:0]const u8, result: usize) void {
    // castor checked that the image has the program, so Linux does not find something that the program needs to start.
    if (linux.errno(result) == .NOENT) {
        std.debug.print("castor: cannot run {s}: its dynamic loader is not in the image\n", .{path});
        return std.debug.print("castor: add the loader to files, or link the program statically\n", .{});
    }
    std.debug.print("castor: cannot run {s}: Linux reported {t}\n", .{ path, linux.errno(result) });
}
