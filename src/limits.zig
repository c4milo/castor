//! The fixed limits of castor. A file that exceeds one fails with a message.

/// The smallest and the largest number that AWS allows.
pub const Range = struct { min: u32, max: u32 };

/// The bytes of one source file.
pub const source_bytes_max: usize = 1 << 20;
/// The memory for the values and the compiled code of all the files of a run.
pub const heap_bytes: usize = 256 << 20;
/// The accounts that the files name.
pub const accounts_max: usize = 64;
/// The regions that the files name. The same region in two accounts counts twice.
pub const regions_max: usize = 512;
/// The resources that the files declare.
pub const resources_max: usize = 4096;

/// The elements of one list or dict of a resource. AWS applies up to 1000 rules of security groups to a network interface.
pub const list_elements_max: usize = 1000;

/// The characters of a tag's value at AWS. The name of most resources becomes a tag.
pub const tag_value_characters_max: usize = 256;
/// The characters of a tag's key at AWS.
pub const tag_key_characters_max: usize = 128;
/// AWS allows 50 tags. castor keeps two, `Name` and `castor:name`.
pub const tags_max: usize = 48;
/// The characters of the name and of the description of a security group at AWS.
pub const security_group_characters_max: usize = 255;
/// The bytes of a machine's user data at AWS, before its encoding in base 64.
pub const user_data_bytes_max: usize = 16 << 10;
/// The characters of the name of an IAM role at AWS.
pub const role_name_characters_max: usize = 64;
/// The characters of the name of an instance profile, a managed policy or an inline policy at AWS.
pub const iam_name_characters_max: usize = 128;
/// The characters of the name of an S3 bucket at AWS.
pub const bucket_name_characters_min: usize = 3;
pub const bucket_name_characters_max: usize = 63;
/// The bits of the largest and the smallest network, and of the largest and the smallest subnet, at AWS.
pub const network_prefix_bits_min: u6 = 16;
pub const network_prefix_bits_max: u6 = 28;
/// The characters of the name of a load balancer, or of a target group, at AWS.
pub const load_balancer_name_characters_max: usize = 32;
/// The characters of the name of a launch template at AWS.
pub const launch_template_name_characters_min: usize = 3;
pub const launch_template_name_characters_max: usize = 128;
/// The characters of the name of an auto scaling group at AWS.
pub const auto_scaling_group_name_characters_max: usize = 255;
/// The seconds and the counts of a health check at AWS.
pub const health_check_interval_seconds: Range = .{ .min = 5, .max = 300 };
pub const health_check_timeout_seconds: Range = .{ .min = 2, .max = 120 };
/// What AWS uses when a file does not say it. The timeout of a check over HTTP has a default of its own.
pub const health_check_interval_seconds_default: u16 = 30;
pub const health_check_timeout_seconds_default: u16 = 10;
pub const health_check_timeout_seconds_default_http: u16 = 6;
pub const health_check_threshold_count: Range = .{ .min = 2, .max = 10 };
/// The characters of the path of a health check at AWS.
pub const health_check_path_characters_max: usize = 1024;
/// The characters of a domain name, and of one label of it. RFC 1035, section 2.3.4, allows
/// 255 bytes in a message, which are 253 characters of text.
pub const domain_name_characters_max: usize = 253;
pub const domain_label_characters_max: usize = 63;
/// The seconds that a resolver can keep a DNS record. RFC 2181, section 8.
pub const record_ttl_seconds_max: u32 = (1 << 31) - 1;
/// The characters of one value of a DNS record at AWS.
pub const record_characters_max: usize = 4000;
/// The characters of the key of an attribute of a load balancer or of a target group at AWS.
pub const attribute_key_characters_max: usize = 256;
/// The characters of the value of an attribute at AWS.
pub const attribute_value_characters_max: usize = 1024;
/// The largest value of the first number of a CAA record, which is one byte. RFC 8659, section 4.1.
pub const record_flags_max: u32 = 255;
/// The largest value of the numbers of an MX or SRV record, which are two bytes.
pub const record_number_max: u32 = 65_535;
/// The characters in one pair of quotes of a TXT record. RFC 1035, section 3.3.
pub const record_string_characters_max: usize = 255;
/// The throughput of a volume of the type gp3 at AWS, in MiB per second.
pub const volume_throughput: Range = .{ .min = 125, .max = 2_000 };
/// The IOPS that a volume of the type gp3 needs at AWS for each MiB per second.
pub const volume_iops_per_throughput: u32 = 4;
