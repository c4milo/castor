//! What the schema of cloud-init says about a value beyond its type. types.zig has one for each field that needs it.

/// Each part applies only to values of its type, as in the schema: `elements_min` says nothing about a text.
pub const Constraint = struct {
    elements_min: usize = 0,
    elements_max: ?usize = null,
    /// The list has no element twice.
    is_unique: bool = false,
    entries_min: usize = 0,
    number_min: ?i64 = null,
    /// A text has this form, or is one of `texts`.
    form: ?Form = null,
    texts: []const []const u8 = &.{},
    key_form: ?Form = null,
    /// The entries of a dict that the schema knows. A dict can have others too.
    settings: []const Setting = &.{},
    /// The dict has one of these entries or more.
    any_of: []const []const u8 = &.{},
    /// For each element of a list.
    element: ?*const Constraint = null,
    /// For each value of a dict that `settings` does not have.
    entry: ?*const Constraint = null,

    pub const Setting = struct {
        key: []const u8,
        kinds: Kinds = .{},
        constraint: Constraint = .{},
        is_required: bool = false,
        /// Why castor refuses the setting, or null when a file can use it.
        refusal: ?[]const u8 = null,
    };

    /// The types that a setting takes. When none is true, it takes every value.
    pub const Kinds = struct {
        boolean: bool = false,
        integer: bool = false,
        number: bool = false,
        text: bool = false,
        none: bool = false,
    };
};

/// The patterns and the formats of the schema.
pub const Form = enum {
    /// Such as `https://example.com/keys`.
    uri,
    hostname,
    /// Such as `2027-01-31`.
    date,
    /// A number of bytes, such as `2G`.
    size,
    /// Words of letters, digits, hyphens and underscores, with commas between them.
    tags,
    /// The name of a setting: letters, digits and underscores.
    word,
    /// The ID of a repository of yum.
    repository_id,
    not_empty,
};
