//! castor: reads Starlark files that declare the resources of a cloud account, OCI images, ISO images, and disk images.
//!
//! This is the library under the program of `main.zig`. Other programs can use it too, as docs/library.md explains. It does
//! no I/O: `src/io/` does it.
const std = @import("std");
const oci_image = @import("oci_image.zig");

/// The interpreter of the files. A program needs it to name a type, such as `alondra.Failure`.
pub const alondra = @import("alondra");
/// `castor adopt`: writes the code for resources that exist.
pub const adopt = @import("adopt/adopt.zig");
pub const adoption_reader = @import("resources/aws/adoption_reader.zig");
/// The name of an AMI at AWS, which `aws.image` gives.
pub const AmiName = @import("resources/aws/ec2_image.zig").AmiName;
/// An account that the files name.
pub const AwsAccount = @import("resources/aws/location.zig").Account;
/// The resources of AWS. Each field has the name of its function in the module `aws`.
pub const AwsResource = @import("resources/aws/aws.zig").Resource;
/// Creates what the files declare and AWS does not have.
pub const apply = @import("apply/apply.zig");
pub const apply_note_of = @import("apply/progress_view.zig").note_of;
/// Writes how far a run of `apply` is, for a person.
pub const ProgressView = @import("apply/progress_view.zig").ProgressView;
pub const ProgressLayout = @import("apply/progress_view.zig").Layout;
/// Writes what a run of `apply` did, as JSON Lines.
pub const ResultLines = @import("apply/result_lines.zig").ResultLines;
/// Sends the requests that create the resources of AWS.
pub const creation = @import("resources/aws/creation.zig");
pub const comparison = @import("resources/aws/comparison.zig");
pub const Comparison = comparison.Comparison;
pub const Configuration = @import("configuration.zig").Configuration;
/// Why castor could not connect to a provider.
pub const ConnectionFailure = @import("connection_failure.zig").ConnectionFailure;
pub const FileReader = oci_image.FileReader;
/// Whether a text can be the name of a project.
pub const is_project_name = @import("resources/project.zig").is_name;
/// The creates whose result castor may not know after a crash.
pub const open_creates = @import("open_creates.zig");
/// The path of the file of a run, for the tag that keeps a second file out of the project.
pub const SourcePath = @import("resources/source_path.zig").SourcePath;
/// Writes what is wrong in the files, for a person to read.
pub const FailureReport = @import("failure_report.zig").FailureReport;
/// Writes the identity that castor uses at each provider.
pub const IdentityShow = @import("identity_show.zig").IdentityShow;
pub const Image = oci_image.Image;
pub const ImageFiles = oci_image.ImageFiles;
pub const ImageContent = oci_image.ImageContent;
/// An ISO image that a file declares.
pub const Iso = @import("iso_image.zig").Iso;
/// A disk image that a file declares.
pub const Disk = @import("disk_image.zig").Disk;
/// Gives the blocks of the disks that `castor apply` sends to AWS.
pub const DiskSource = @import("resources/aws/disk_source.zig").DiskSource;
pub const disk_block_bytes = @import("resources/aws/disk_source.zig").block_bytes;
pub const DiskMemory = @import("resources/aws/disk_source.zig").DiskMemory;
pub const find_needed_disks = @import("resources/aws/disk_source.zig").find_needed;
/// The files for a container that compiles a kernel.
pub const KernelRecipe = @import("linux_kernel/linux_kernel.zig").Recipe;
/// Writes the declared resources, a comparison or a failure as JSON Lines.
pub const JsonShow = @import("json_show.zig").JsonShow;
pub const is_account_id = @import("resources/aws/location.zig").is_account_id;
/// A Linux kernel, and the image whose files it starts with.
pub const System = @import("system_checks.zig").System;
/// What castor keeps of a certificate for Secure Boot that it checked.
pub const CheckedCertificate = @import("system_checks.zig").CheckedCertificate;
/// The systems of an ISO image or a disk image.
pub const Systems = @import("system_checks.zig").Systems;
pub const limits = @import("limits.zig");
pub const path = @import("path.zig");
/// The provider of a type of resources, such as `.aws` for `ResourceType("aws.subnet")`.
pub const provider_of = @import("resources/resource.zig").provider_of;
/// Writes what `castor adopt` found, for a person or a program to read.
pub const AdoptionReport = @import("adopt/report.zig").AdoptionReport;
pub const request_retry = @import("request_retry.zig");
/// Keeps the requests of a program under the limits of a provider.
pub const request_limiter = @import("request_limiter.zig");
/// Writes what the files declare, for a person to read.
pub const show = @import("show.zig").show;
pub const ComparisonOptions = @import("show_comparison.zig").Options;
/// Writes what castor would do so that AWS has what the files declare, for a person to read.
pub const show_comparison = @import("show_comparison.zig").show_comparison;
/// Writes that another file has the same project.
pub const show_other_file = @import("show_comparison.zig").show_other_file;
pub const show_refused_adoption = @import("show_comparison.zig").show_refused_adoption;
pub const show_same_name = @import("show_comparison.zig").show_same_name;
pub const SecretReader = @import("builtin/encrypted_secret.zig").SecretReader;
pub const SecretReference = @import("builtin/encrypted_secret.zig").SecretReference;
/// Writes what castor does with the ISO image of a host.
pub const ImageChangeShow = @import("show_image_change.zig").ImageChangeShow;
pub const OldImage = @import("show_image_change.zig").OldImage;
pub const hidden_image = @import("show_image_change.zig").hidden_image;
pub const show_classical_key_exchange = @import("show_image_change.zig").show_classical_key_exchange;
pub const show_boot = @import("show_image_change.zig").show_boot;
pub const VisibleText = @import("uikit").VisibleText;
/// Reads the URL of a BMC.
pub const parse_redfish_url = @import("resources/redfish/url.zig").parse_service;

/// Reads the resources that the files use and do not declare.
pub const DataSourceProblem = @import("resources/aws/data_source_reader.zig").Problem;
pub const DataSourceReader = @import("resources/aws/data_source_reader.zig").DataSourceReader;
/// Writes what is wrong with the data sources, for a person to read.
pub const LookupReport = @import("lookup_report.zig").LookupReport;

pub const Provider = @import("resources/resource.zig").Provider;

/// The type of the resources that a function declares, such as `ResourceType("aws.subnet")`.
pub fn ResourceType(comptime function: []const u8) type {
    return @FieldType(@import("resources/resource.zig").Resource, function);
}

comptime {
    // stdx's C code links only together with its Zig part. No code of castor uses that part until it sends requests, so
    // this line names a function that does.
    _ = &@import("stdx").crypto.init;
}

test {
    std.testing.refAllDecls(@This());
    // No declaration here leads to the tests of these files.
    _ = @import("builtin/cidr.zig");
    _ = @import("builtin/cloud_init/cloud_config.zig");
    _ = @import("hidden_strings.zig");
    _ = @import("secret_arguments.zig");
    _ = @import("json_lines.zig");
    _ = @import("long_quotes.zig");
    _ = @import("masked_calls.zig");
    _ = @import("masked_messages.zig");
    _ = @import("message_parts.zig");
    _ = @import("source_tokens.zig");
    _ = @import("value_finder.zig");
    _ = @import("resources/aws/checks.zig");
    _ = @import("resources/aws/database_window.zig");
    _ = @import("resources/aws/kms_key.zig");
    _ = @import("resources/aws/policy_document.zig");
    _ = @import("resources/aws/resource_reader.zig");
    _ = @import("resources/aws/server_certificate.zig");
    _ = @import("resources/aws/trust_policy.zig");
    _ = @import("resources/aws/vpc_endpoint_comparison.zig");
    _ = @import("resources/checks.zig");
    _ = @import("resources/coreweave/ip_block.zig");
    _ = @import("resources/redfish/computer_system.zig");
    _ = @import("resources/redfish/url.zig");
}
