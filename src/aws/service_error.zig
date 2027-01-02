//! An error that a service gives, and whether to send the request again.
const std = @import("std");

pub const ServiceError = struct {
    /// The status of the HTTP response.
    status: u16,
    /// The name of the error, such as `InvalidVpcID.NotFound`. Empty when the response has none, as when a proxy wrote it.
    code: []const u8 = "",
    /// What the service says to a person. Empty when the response has none.
    message: []const u8 = "",
    /// What the support of AWS asks for. Empty when the body has none: AWS KMS sends it in the header `x-amzn-requestid`.
    request_id: []const u8 = "",

    pub const Kind = enum {
        /// The service refused the request, and the same request fails again. There is one exception: an ID that is not found
        /// can be that of a new resource, which the service does not show yet.
        non_retryable,
        /// The account sent too many requests. The service did nothing, so any request can go again after a wait.
        throttling,
        /// The service failed or was busy, and may have done the work. After a wait, a read can go again. A request that creates a
        /// resource needs a read first, unless it has a client token.
        transient,
    };

    pub fn kind(service_error: ServiceError) Kind {
        if (is_one_of(service_error.code, &throttling_codes) or service_error.status == 429) return .throttling;
        // AWS gives the status 500 for these, such as `InsufficientAddressCapacity`, but it made nothing.
        if (std.mem.startsWith(u8, service_error.code, "Insufficient")) return .non_retryable;
        // "Error retries" of the EBS direct APIs: of the errors with this code, only this one can pass.
        if (std.mem.eql(u8, service_error.code, "ValidationException") and std.mem.startsWith(u8, service_error.message, "Failed to read block data")) return .transient;
        if (is_one_of(service_error.code, &transient_codes) or service_error.status >= 500) return .transient;
        return .non_retryable;
    }
};

// Both lists come from "Retry behavior" in the AWS SDKs and Tools Reference Guide. `ConcurrentModification` and
// `EntityTemporarilyUnmodifiable` come from the API reference of IAM, which says to send the request again. `ConcurrentLimitExceededException`
// and `RequestThrottleException` come from the reference and the user guide of the EBS direct APIs.
const throttling_codes = [_][]const u8{
    "BandwidthLimitExceeded",   "EC2ThrottledException",                  "LimitExceededException",
    "PriorRequestNotComplete",  "ProvisionedThroughputExceededException", "RequestLimitExceeded",
    "RequestThrottled",         "RequestThrottledException",              "SlowDown",
    "ThrottledException",       "Throttling",                             "ThrottlingException",
    "TooManyRequestsException", "TransactionInProgressException",         "ConcurrentLimitExceededException",
    "RequestThrottleException",
};
const transient_codes = [_][]const u8{ "ConcurrentModification", "EntityTemporarilyUnmodifiable", "IDPCommunicationError", "InternalError", "RequestTimeout", "RequestTimeoutException" };

fn is_one_of(code: []const u8, codes: []const []const u8) bool {
    for (codes) |known| {
        if (std.mem.eql(u8, code, known)) return true;
    }
    return false;
}

test "the code says more than the status" {
    const cases = [_]struct { u16, []const u8, ServiceError.Kind }{
        .{ 400, "InvalidVpcID.NotFound", .non_retryable },
        .{ 403, "UnauthorizedOperation", .non_retryable },
        .{ 503, "RequestLimitExceeded", .throttling },
        .{ 400, "Throttling", .throttling },
        .{ 429, "", .throttling },
        .{ 400, "ConcurrentLimitExceededException", .throttling },
        .{ 400, "RequestThrottleException", .throttling },
        .{ 400, "ValidationException", .non_retryable },
        .{ 400, "RequestTimeout", .transient },
        .{ 409, "ConcurrentModification", .transient },
        .{ 409, "EntityTemporarilyUnmodifiable", .transient },
        .{ 409, "EntityAlreadyExists", .non_retryable },
        .{ 400, "IDPCommunicationError", .transient },
        .{ 500, "InternalError", .transient },
        .{ 500, "InsufficientAddressCapacity", .non_retryable },
        .{ 502, "", .transient },
    };
    for (cases) |case| try std.testing.expectEqual(case[2], (ServiceError{ .status = case[0], .code = case[1] }).kind());
    try std.testing.expectEqual(.transient, (ServiceError{ .status = 400, .code = "ValidationException", .message = "Failed to read block data" }).kind());
}
