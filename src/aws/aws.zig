//! A client of the APIs of Amazon Web Services, with no I/O. It writes and signs a request, the caller sends it,
//! and the client reads the response.
//!
//! It depends on colibri and stdx alone, holds no state between two requests, and allocates nothing. In the file of a
//! service, each operation is a struct with the name that AWS gives it, and its fields are the parameters. Its
//! `Output` is the type of the answer.
//!
//! Another project imports the module `aws` of `b.dependency("castor", .{ .target = target, .release = is_release })`. A
//! program can link only one colibri and one stdx, so a project that has its own gives them to the module with `addImport`.
pub const Credentials = @import("credentials.zig").Credentials;
pub const auto_scaling = @import("auto_scaling/auto_scaling.zig");
pub const ebs = @import("ebs.zig");
pub const ec2 = @import("ec2/ec2.zig");
pub const endpoint = @import("endpoint.zig");
pub const elastic_load_balancing_v2 = @import("elastic_load_balancing_v2/elastic_load_balancing_v2.zig");
pub const iam = @import("iam/iam.zig");
pub const kms = @import("kms.zig");
pub const rds = @import("rds.zig");
pub const region = @import("region");
pub const limits = @import("limits.zig");
pub const process_credentials = @import("process_credentials.zig");
pub const profile = @import("profile.zig");
pub const sts = @import("sts/sts.zig");
pub const timestamp = @import("timestamp.zig");
pub const ServiceError = @import("service_error.zig").ServiceError;
pub const Answer = @import("response.zig").Answer;
pub const Request = @import("request.zig").Request;
pub const query_content_type = @import("request.zig").query_content_type;
pub const write_unsigned = @import("request.zig").write_unsigned;
pub const Response = @import("response.zig").Response;
pub const unknown_elements = @import("unknown_elements.zig");

test {
    // colibri's C code links only together with its Zig part. `-Dtest-filter` can leave out every test that signs, so this
    // line names a function that uses that part.
    _ = &@import("colibri").sigv4.Request.sign;
    _ = auto_scaling;
    _ = @import("auto_scaling/auto_scaling_test.zig");
    _ = ebs;
    _ = ec2;
    _ = @import("ec2/ec2_instance_test.zig");
    _ = @import("ec2/ec2_connection_test.zig");
    _ = @import("ec2/ec2_test.zig");
    _ = @import("ec2/request_rate.zig");
    _ = endpoint;
    _ = elastic_load_balancing_v2;
    _ = @import("elastic_load_balancing_v2/elastic_load_balancing_v2_test.zig");
    _ = iam;
    _ = @import("iam/iam_test.zig");
    _ = kms;
    _ = @import("credentials.zig");
    _ = @import("parameter_name.zig");
    _ = process_credentials;
    _ = profile;
    _ = @import("query.zig");
    _ = rds;
    _ = @import("request.zig");
    _ = @import("response.zig");
    _ = @import("response_test.zig");
    _ = @import("service_error.zig");
    _ = sts;
    _ = @import("sts/sts_test.zig");
    _ = timestamp;
    _ = unknown_elements;
}
