//! provider-imports: a file of `src/resources/` imports nothing of another provider.
//!
//! Each folder of `src/resources/` has the files of one provider. A file directly in `src/resources/` belongs to no
//! provider, so it cannot import from these folders. Only `resource.zig` can, because it joins the resources of all
//! providers. The module `aws` (`src/aws/`) counts as a part of the provider AWS. The rule sees only the path of an
//! import, and not what a file outside `src/resources/` passes on.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const ast = pepegrillo.lint.ast;
const report = pepegrillo.lint.report;

const resources = "src/resources/";
const joining_file = "resource.zig";
/// The modules that belong to the provider with the same name.
const provider_modules = [_][]const u8{"aws"};
const path_bytes_max = 4096;

pub const name = "provider-imports";

pub fn check(context: *report.Context, file: *const report.File) !void {
    const start = std.mem.find(u8, file.path, resources) orelse return;
    const path = file.path[start + resources.len ..];
    if (std.mem.eql(u8, path, joining_file)) return;
    const tree = file.tree orelse return;
    for (0..tree.nodes.len) |index| {
        const node: std.zig.Ast.Node.Index = @enumFromInt(index);
        const imported = ast.imported_path(tree, node) orelse continue;
        var buffer: [path_bytes_max]u8 = undefined;
        const provider = try find_provider(&buffer, path, imported) orelse continue;
        if (std.mem.eql(u8, provider, first_folder(path) orelse "")) continue;
        const location = ast.node_location(tree, node);
        try context.findings.add(file.path, location.line, location.column, name, "@import(\"{s}\") belongs to the provider {s}; in " ++ resources ++ ", only the files of that provider and " ++ joining_file ++ " can import it", .{ imported, provider });
    }
}

/// The provider that the import belongs to, or null. `path` starts after `src/resources/`. The result can be in `buffer`.
fn find_provider(buffer: []u8, path: []const u8, imported: []const u8) !?[]const u8 {
    for (provider_modules) |module| {
        if (std.mem.eql(u8, imported, module)) return module;
    }
    var allocator: std.heap.FixedBufferAllocator = .init(buffer);
    // `/` stands for the root of the repository, so that `..` in an import resolves.
    const folder = std.fs.path.dirnamePosix(path) orelse "";
    const target = try std.fs.path.resolvePosix(allocator.allocator(), &.{ "/" ++ resources, folder, imported });
    return first_folder(std.mem.cutPrefix(u8, target, "/" ++ resources) orelse return null);
}

fn first_folder(path: []const u8) ?[]const u8 {
    const folder, _ = std.mem.cutScalar(u8, path, '/') orelse return null;
    return folder;
}
