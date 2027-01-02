//! Reads the answer of a service into the types that AWS's model gives.
const std = @import("std");
const stdx = @import("stdx");
const limits = @import("limits.zig");
const ServiceError = @import("service_error.zig").ServiceError;

const CpuFeatures = stdx.platform.CpuFeatures;
const json = stdx.encoding.json;
const xml = stdx.encoding.xml;

/// What a service answers to an operation, such as `ec2.CreateVpc`.
pub fn Answer(comptime Operation: type) type {
    return union(enum) {
        output: Operation.Output,
        service_error: ServiceError,
    };
}

/// The HTTP response to one request, with its whole body.
pub const Response = struct {
    status: u16,
    body: []const u8,
    /// The value of the header `x-amzn-errortype`. Some services have the code of an error there, and not in the body.
    error_type: []const u8 = "",

    /// `NoSpaceLeft`: `storage` is too short for the answer. Any other error: the body is not the answer of `Operation`.
    /// After any error the service may have done the work. So look for the resource before you send a request that creates
    /// one again.
    pub const Error = xml.ValueDecodeError || error{InvalidAnswer};

    /// Reads the answer to a request with `Operation`. The answer keeps its texts and its lists in `storage`, and points to
    /// nothing in the body. `features` is the program's one `CpuFeatures.detect()`.
    pub fn read(response: Response, comptime Operation: type, features: CpuFeatures, storage: []u8) Error!Answer(Operation) {
        if (@hasDecl(Operation, "read_output")) return response.read_json(Operation, features, storage);
        // Only the protocol of EC2 has no `list_member_name`, and its answers and errors have a form of their own.
        const is_ec2 = Operation.service.list_member_name == null;
        if (response.is_error()) {
            return .{ .service_error = try response.read_error(if (is_ec2) Ec2Error else QueryError, features, storage) };
        }
        const Document = if (Operation.Output == void) Done else if (is_ec2) Operation.Output else QueryResponse(Operation);
        const document = try decode(Document, Operation.action ++ "Response", response.body, features, storage);
        const output: Operation.Output = if (Operation.Output == void) {} else if (is_ec2) document else document.result;
        try check_lists(Operation.Output, output);
        return .{ .output = output };
    }

    fn is_error(response: Response) bool {
        return response.status < 200 or response.status > 299;
    }

    fn read_json(response: Response, comptime Operation: type, features: CpuFeatures, storage: []u8) Error!Answer(Operation) {
        if (response.is_error()) return .{ .service_error = try response.read_json_error(features, storage) };
        return .{ .output = try Operation.read_output(response.body, features, storage) };
    }

    /// The error of a service that answers in JSON. Its request ID is in the header `x-amzn-requestid`, which this does not see.
    fn read_json_error(response: Response, features: CpuFeatures, storage: []u8) error{NoSpaceLeft}!ServiceError {
        const error_type = if (response.error_type.len > 0) try copy_text(response.error_type, storage) else try find_json_text(response.body, "__type", features, storage);
        // The type can have a namespace before "#", and a URI after ":" (Smithy, "AWS JSON 1.1 protocol").
        const code = without_namespace(error_type[0 .. std.mem.findScalar(u8, error_type, ':') orelse error_type.len]);
        const rest = storage[error_type.len..];
        var message = try find_json_text(response.body, "message", features, rest);
        if (message.len == 0) message = try find_json_text(response.body, "Message", features, rest);
        return .{ .status = response.status, .code = code, .message = message };
    }

    fn read_error(response: Response, comptime Document: type, features: CpuFeatures, storage: []u8) error{NoSpaceLeft}!ServiceError {
        const document = decode(Document, Document.root_name, response.body, features, storage) catch |reason| switch (reason) {
            error.NoSpaceLeft => return error.NoSpaceLeft,
            // A proxy can write a response of its own.
            else => return .{ .status = response.status },
        };
        const details = document.details();
        return .{ .status = response.status, .code = details.code, .message = details.message, .request_id = document.request_id };
    }
};

fn without_namespace(name: []const u8) []const u8 {
    return if (std.mem.findScalar(u8, name, '#')) |index| name[index + 1 ..] else name;
}

/// Copies the text of a member of an object to `storage`. The text is empty when the body has no such member, or is not JSON, as
/// when a proxy wrote it.
pub fn find_json_text(body: []const u8, name: []const u8, features: CpuFeatures, storage: []u8) error{NoSpaceLeft}![]const u8 {
    const member = json.find_member(body, name, storage, features) catch |reason| return if (reason == error.NoSpaceLeft) error.NoSpaceLeft else "";
    const text = switch (member orelse return "") {
        .string => |string| string,
        else => return "",
    };
    // One with an escape is there already.
    return copy_text(text, storage);
}

fn copy_text(text: []const u8, storage: []u8) error{NoSpaceLeft}![]const u8 {
    if (text.len > storage.len) return error.NoSpaceLeft;
    @memmove(storage[0..text.len], text);
    return storage[0..text.len];
}

/// The answer to a request that gives nothing back.
const Done = struct {};

/// The query protocol puts the output in an element of its own, such as `GetRoleResult`.
fn QueryResponse(comptime Operation: type) type {
    return struct {
        result: Operation.Output,

        pub const xml_fields: xml.Fields(@This()) = .{ .result = .{ .name = Operation.action ++ "Result" } };
    };
}

const Details = struct {
    code: []const u8 = "",
    message: []const u8 = "",

    pub const xml_name_style = .pascal_case;
};

const Ec2Error = struct {
    errors: []const Details,
    request_id: []const u8 = "",

    const root_name = "Response";
    pub const xml_fields: xml.Fields(@This()) = .{
        .errors = .{ .name = "Errors", .item_name = "Error" },
        .request_id = .{ .name = "RequestID" },
    };

    fn details(document: Ec2Error) Details {
        return if (document.errors.len == 0) .{} else document.errors[0];
    }
};

const QueryError = struct {
    @"error": Details,
    request_id: []const u8 = "",

    const root_name = "ErrorResponse";
    pub const xml_name_style = .pascal_case;

    fn details(document: QueryError) Details {
        return document.@"error";
    }
};

/// The answer to a request that creates a resource can be a list, which always has that resource.
fn check_lists(comptime Output: type, output: Output) error{MissingField}!void {
    if (Output == void or !@hasDecl(Output, "not_empty")) return;
    inline for (Output.not_empty) |name| {
        if (@field(output, name).len == 0) return error.MissingField;
    }
}

fn decode(comptime Document: type, root_name: []const u8, body: []const u8, features: CpuFeatures, storage: []u8) xml.ValueDecodeError!Document {
    var parser_storage: xml.Storage(limits.response_xml) = undefined;
    var parser: xml.Parser = .init(parser_storage.memory(), .{ .features = features, .allow_doctype = false });
    parser.set_input(body);
    return xml.decode_value(Document, root_name, &parser, storage);
}
