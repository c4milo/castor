//! The root of the tests that use castor as a module. They are one program, because each program compiles castor and
//! what it needs again, and that takes minutes in ReleaseSafe. When a new test file imports castor, import that file
//! here, or in a file that this one imports. Do not give it a module of its own in build.zig.
test {
    _ = @import("apply_image_test.zig");
    _ = @import("apply_show_test.zig");
    _ = @import("apply_test.zig");
    _ = @import("aws_required_test.zig");
    _ = @import("comparison_layout_test.zig");
    _ = @import("comparison_test.zig");
    _ = @import("configuration_test.zig");
    _ = @import("data_source_reader_test.zig");
    _ = @import("data_source_test.zig");
    _ = @import("dependency_test.zig");
    _ = @import("disk_image_test.zig");
    _ = @import("ecr_test.zig");
    _ = @import("iso_image_test.zig");
    _ = @import("s3_object_test.zig");
    _ = @import("library_test.zig");
    _ = @import("masked_lookup_test.zig");
    _ = @import("oci_image_test.zig");
    _ = @import("open_creates_test.zig");
    _ = @import("project_test.zig");
    _ = @import("redfish_test.zig");
    _ = @import("show_data_source_test.zig");
    _ = @import("show_test.zig");
    _ = @import("encrypted_secret_test.zig");
    _ = @import("secret_report_test.zig");
}
