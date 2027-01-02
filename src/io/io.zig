//! io: what castor does outside its own memory. It reads the Starlark files and the files of an image, writes the images, and
//! sends signed requests to an emulator of AWS, and requests to a Redfish service. It knows nothing about the command line.
pub const aws_client = @import("aws_client.zig");
pub const disk_file = @import("disk_file.zig");
pub const http_client = @import("http_client.zig");
pub const image_layout = @import("image_layout.zig");
pub const iso_file = @import("iso_file.zig");
pub const kernel_cache = @import("kernel_cache.zig");
pub const LayerFiles = @import("layer_files.zig").LayerFiles;
pub const redfish_client = @import("redfish_client.zig");
pub const RedfishClient = redfish_client.RedfishClient;
pub const RootFolder = @import("root_folder.zig").RootFolder;
pub const secret_files = @import("secret_files.zig");
pub const SecretFiles = secret_files.SecretFiles;
pub const ServerCertificates = @import("server_certificates.zig").ServerCertificates;
pub const source_files = @import("source_files.zig");
pub const state_folder = @import("state_folder.zig");
pub const system_files = @import("system_files.zig");
pub const TemporaryDisks = @import("temporary_disks.zig").TemporaryDisks;
pub const PrivateKey = @import("boot").PrivateKey;

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = @import("castor");
    _ = aws_client;
    _ = @import("aws_client_test.zig");
    _ = @import("aws_create_test.zig");
    _ = @import("aws_credential_source.zig");
    _ = @import("aws_endpoint.zig");
    _ = @import("aws_failure.zig");
    _ = @import("aws_identity.zig");
    _ = @import("aws_pacer.zig");
    _ = @import("aws_sessions.zig");
    _ = @import("credential_process.zig");
    _ = http_client;
    _ = @import("network.zig");
    _ = @import("root_certificates.zig");
    _ = @import("secret_filter.zig");
    _ = disk_file;
    _ = image_layout;
    _ = iso_file;
    _ = kernel_cache;
    _ = RedfishClient;
    _ = RootFolder;
    _ = secret_files;
    _ = ServerCertificates;
    _ = source_files;
    _ = state_folder;
    _ = system_files;
    _ = @import("disk_file_test.zig");
    _ = @import("image_tree_test.zig");
    _ = @import("iso_file_test.zig");
    _ = @import("layer_files_test.zig");
    _ = @import("temporary_disks_test.zig");
}
