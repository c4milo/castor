//! The limits of the fake services.
pub const resources_max: usize = 24;
/// The rules of all the security groups of a region. They need more pages than castor reads of one list.
pub const rules_max: usize = 240;
/// AWS allows 50 tags.
pub const tags_max: usize = 50;
/// The bytes of a text. The value of a tag can have 256 characters, of up to 4 bytes each.
pub const text_bytes_max: usize = 256 * 4;
/// The filters of a request, the values of a filter, and the IDs of a request.
pub const list_max: usize = 200;
/// The blocks at the start of a snapshot that the service keeps.
pub const snapshot_blocks_max: usize = 16;
/// The security groups of an instance.
pub const instance_groups_max: usize = 16;
/// The most resources on a page. A request can ask for fewer.
pub const page_max: usize = 1000;
/// The most prefix lists, or entries of one, on a page.
pub const prefix_list_page_max: usize = 100;
