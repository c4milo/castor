//! The limits of castor, and the limits of AWS, of CoreWeave and of DNS that its checks use. A file that exceeds one fails with a
//! message.

pub const Range = @import("dique").Range;

// The limits of castor.

pub const source_bytes_max: usize = 1 << 20;
/// The `.star` files in one folder and its subfolders that one run of `castor fmt` formats.
pub const folder_files_max: usize = 10_000;
/// How deep a value in the JSON file of `--arguments` can nest.
pub const arguments_depth_max: usize = 64;
/// The memory for the values and the compiled code of all the files of a run.
pub const heap_bytes: usize = 256 << 20;
/// The steps of all the files of a run, or of one file that `castor fmt` formats. In a run, a step is a small part of the
/// work, such as a call or an iteration of a loop, and the README of alondra has the list. In `castor fmt`, it is a token.
pub const steps_max: u64 = 100_000_000;
pub const accounts_max: usize = 64;
/// The same region in two accounts counts twice.
pub const regions_max: usize = 512;
pub const resources_max: usize = 4096;
/// The dependencies of all the resources together. Each one is an earlier resource that a later one waits for.
pub const dependencies_max: usize = 64 * resources_max;
/// The resources that the files use and do not declare. The VPC of a subnet or of a security group counts too.
pub const data_sources_max: usize = 1024;
/// The tags that select one data source. AWS allows 50 tags for a resource.
pub const data_source_tags_max: usize = 50;
/// The IPv4 blocks of all the VPCs that castor reads, 8 for each data source on average. AWS allows 5 for a VPC, and up to 50
/// on request.
pub const data_source_blocks_max: usize = 8 * data_sources_max;
/// The texts that castor keeps of the data sources, and of the requests for them.
pub const data_source_text_bytes_max: usize = 4 << 20;
/// The mistakes in all data sources: a wrong value counts once for each parameter.
pub const data_source_problems_max: usize = 4 * data_sources_max;
/// The checks that castor cannot do before it has read the data sources, or at all. An `aws.subnet` can have 6.
pub const unchecked_max: usize = 8 * resources_max;
/// The IDs that castor shows when several resources match one data source.
pub const shown_matches_max: usize = 10;
/// The elements of one list or dict of a resource, the files of one image, or the blocks of one `cidr_overlaps`. AWS
/// applies up to 1000 rules of security groups to a network interface.
pub const list_elements_max: usize = 1000;
/// The levels of lists and dicts in a value of `cloud_config` for which cloud-init has no type.
pub const cloud_config_depth_max: usize = 32;
/// The characters of a key of `cloud_config`, as JSON writes it. PyYAML, which reads the file for cloud-init, allows 1024 with
/// the quotes.
pub const cloud_config_key_characters_max: usize = 1022;

/// The calls of `mask`.
pub const masked_texts_max: usize = 16 * resources_max;
/// The calls of `encrypted_secret`.
pub const secrets_max: usize = resources_max;
/// The levels of objects in a file of secrets.
pub const secret_key_names_max: usize = 32;
/// For each name that leads to a secret.
pub const secret_key_characters_max: usize = 1024;
pub const secret_path_characters_max: usize = 1024;
/// The people and the programs that can read one file of secrets.
pub const secret_readers_max: usize = 64;
pub const secret_file_bytes_max: usize = 1 << 20;
/// The file with the keys of a person.
pub const secret_key_file_bytes_max: usize = 1 << 16;
/// What a person can type for one secret. A terminal keeps only about 1000 bytes of a line on macOS, and 4095 on Linux.
pub const secret_line_bytes_max: usize = 1000;

/// For the OCI images, for the ISO images, and for the disk images.
pub const images_max: usize = 64;
/// The distribution specification of OCI advises 255 characters for the name of the registry and the image together.
pub const image_name_bytes_max: usize = 128;
/// For each path of `files`, and for each argument of the entrypoint.
pub const image_path_characters_max: usize = 1024;
/// The longest name of a file or a folder on Linux.
pub const image_file_name_bytes_max: usize = 255;
/// The files, folders and links of one `rootfs`. Debian with systemd has about 10,000.
pub const rootfs_entries_max: usize = 100_000;
/// The paths and the links of one `rootfs` together.
pub const rootfs_path_bytes_max: usize = 16 << 20;
/// The memory for the configuration, the manifest, the index and Docker's manifest.json of one image.
pub const image_documents_bytes: usize = 64 << 10;
/// For each kernel of an ISO image or a disk image. castor keeps it in memory.
pub const kernel_bytes_max: u64 = 128 << 20;
/// For the kernel and the files of one system together. They must fit twice in the memory of a computer.
pub const system_bytes_max: u64 = 1 << 30;
/// The most that Linux takes on amd64. On arm64, it is the same.
pub const kernel_cmdline_characters_max: usize = 2047;

/// AWS documents no limit for it.
pub const network_interface_description_characters_max: usize = 255;
/// For the description of a group of RDS, and for the name and the value of a parameter. AWS documents no limit for them.
pub const database_text_characters_max: usize = 4096;

/// AWS documents no limit for it.
pub const transit_gateway_description_characters_max: usize = 255;
/// AWS documents no limit for it.
pub const vpc_endpoint_service_name_characters_max: usize = 255;

/// The text of one part of a mistake, such as how to repair it.
pub const mistake_text_bytes: usize = 512;
/// The way from a call to a wrong value: each argument, key and index counts as one.
pub const mistake_steps_max: usize = 16;
/// The lines of a file that castor shows before a wrong value.
pub const source_lines_before_mistake: usize = 3;

/// The fields of all resources with another value at AWS than in the files.
pub const differences_max: usize = 8 * resources_max;
/// The tags at AWS of the resources whose tags differ.
pub const different_tags_max: usize = 16 * resources_max;
/// The rules at AWS of the security groups whose rules differ.
pub const different_security_group_rules_max: usize = 4 * resources_max;
/// The entries at AWS of the prefix lists whose entries differ.
pub const different_prefix_list_entries_max: usize = 4 * resources_max;
/// The IDs at AWS in the lists that differ, such as the security groups of an instance.
pub const different_ids_max: usize = 4 * resources_max;
/// The texts that a comparison with AWS keeps: IDs, tags and other values.
pub const comparison_text_bytes_max: usize = 16 << 20;
/// The resources, or the rules of a security group, on one page of an answer. AWS allows from 5 to 1000, but 100 at most for
/// route tables.
pub const page_resources_max: i32 = 50;
/// The tags on one page of `DescribeTags`, the most that AWS allows. One tag takes less than 3 kB.
pub const page_tags_max: i32 = 1000;
/// The values of all the filters of one request to EC2 ("Filtering considerations" of the EC2 User Guide).
pub const filter_values_max: usize = 200;
/// The filters of one request to EC2.
pub const filters_max: usize = 50;
/// The text of a filter for a tag: `tag:` and the key, or the value, where each character can have 4 bytes.
pub const tag_filter_bytes_max: usize = 4 * tag_value_characters_max;
/// The pages of one list: the resources of one type in one region, or the rules of one security group.
pub const answer_pages_max: usize = 200;
/// The memory for one page. The tags of a resource take 77 kB of text at most: 50 keys of 512 bytes and
/// values of 1024.
pub const page_answer_bytes: usize = 4 << 20;
/// The memory for an answer about one resource.
pub const resource_answer_bytes: usize = 128 << 10;

/// The values of `--id` or `--vpc` in one run of `castor adopt`, and the tags of `--tag`.
pub const adopt_selectors_max: usize = 200;
/// The data sources in the code of `castor adopt`. Each can need another one for its VPC.
pub const adopt_lookups_max: usize = data_sources_max / 2;
/// The settings of all resources that `castor adopt` finds and that castor has no argument for.
pub const adopt_settings_max: usize = 4 * resources_max;
/// The arguments of all the rules of security groups that `castor adopt` finds.
pub const adopt_rule_arguments_max: usize = 5 * different_security_group_rules_max;
/// The bytes of a variable that `castor adopt` makes from the name of a resource, before it adds the type.
pub const adopt_variable_name_bytes_max: usize = 64;
/// The texts of all the variables in the code of `castor adopt`, with the ones that were in use already.
pub const adopt_variable_text_bytes_max: usize = adopt_variable_name_bytes_max * (10 * resources_max + adopt_lookups_max);

/// The attempts of one request that the provider throttles, or that fails for a short time.
pub const request_attempts_max: usize = 5;
/// One for each operation in each region of each account.
pub const request_buckets_max: usize = 48 * regions_max;

/// The resources that castor creates at the same time.
pub const concurrent_creates_max: usize = 10;
/// How long AWS can take to show a resource that it made, and how long castor repeats a request that fails. The EC2 documentation says
/// to ask again for up to a few minutes.
pub const visible_seconds_max: u64 = 3 * 60;
/// How long AWS can take to make a resource available. A NAT gateway takes some minutes.
pub const ready_seconds_max: u64 = 15 * 60;
/// For the file with the creates whose result castor does not know.
pub const state_bytes_max: usize = 4 << 20;

/// How long the write of the state can take before a create. The text has the time from before the write, and the next run counts from it.
pub const state_write_seconds_max: u64 = 10;
/// The attempts to write the state within that time.
pub const state_writes_max: usize = 2;

/// How often castor writes the lock of a state in a bucket again.
pub const lock_renewal_seconds: u64 = 30;
/// How often castor reads the lock of another run, to see whether it changes.
pub const lock_read_seconds: u64 = 5;
/// How long after its last renewal castor can send a create.
pub const lock_valid_seconds: u64 = 3 * 60;
/// How long a lock stays the same before castor takes it from a run that is gone.
pub const lock_lost_seconds: u64 = 5 * 60;

/// The memory for the body of a request. The user data takes most of it: base 64 and then percent-encoding.
pub const request_body_bytes: usize = 128 << 10;
/// The memory for the body of a response, before castor reads its values.
pub const response_body_bytes: usize = 8 << 20;
/// The memory for the headers of a response.
pub const http_header_bytes_max: usize = 16 << 10;
pub const http_connect_seconds_max: u64 = 10;
pub const http_handshake_seconds_max: u64 = 10;
/// How long castor waits for the next byte of an answer.
pub const http_read_seconds_max: u64 = 30;
/// The HTTP clients of one `Network` that are open at the same time: the client of AWS, and the one of the bucket for the state.
pub const http_clients_max: usize = 2;
/// The time limit for a name lookup.
pub const name_lookup_seconds_max: u64 = 30;
/// The maximum number of IPv4 addresses, and also of IPv6 addresses, that castor tries for one name.
pub const http_addresses_per_family_max: usize = 4;

/// The memory for one answer of a BMC, and for all that castor keeps of them during one login.
pub const redfish_answer_bytes: usize = 1 << 20;
/// How long castor waits for the next byte of an answer. Some BMCs answer only after they have opened the image.
pub const redfish_read_seconds_max: u64 = 120;
pub const redfish_session_bytes: usize = 16 << 20;
/// The file of `certificate`.
pub const redfish_certificate_file_bytes_max: usize = 64 << 10;
/// The certificates in it. chapulin takes 4 keys for one server.
pub const redfish_certificates_max: usize = 4;

/// For TCP and UDP. Port 0 is reserved.
pub const port: Range = .{ .min = 1, .max = 65_535 };

// The limits of AWS. A count of characters counts those of Unicode.

pub const tag_key_characters_max: usize = 128;
pub const tag_value_characters_max: usize = 256;
/// AWS allows 50 tags. castor keeps three for `castor:project`, `castor:name` and `castor:source`, and one more for a later use of
/// its own.
pub const tags_max: usize = 46;
pub const project_name_characters_max: usize = 63;
/// For the name of a security group, and for the description of a group or of a rule.
pub const security_group_characters_max: usize = 255;
/// AWS allows five IPv4 blocks for a VPC, and raises the quota to 50 when a person asks.
pub const vpc_ipv4_blocks_max: usize = 50;
pub const network_acl_rule_number: Range = .{ .min = 1, .max = 32_766 };
/// In one direction. It is the most that AWS allows on request, and an account starts with 20.
pub const network_acl_entries_max: usize = 40;
/// For the DNS, NTP and NetBIOS servers of DHCP options, each.
pub const dhcp_servers_max: usize = 4;
pub const dhcp_ipv6_lease_seconds: Range = .{ .min = 140, .max = (1 << 31) - 1 };
pub const log_group_name_characters_max: usize = 512;
/// For the ICMP type and the ICMP code of a rule. Each one is a byte in the packet, and -1 means all of them.
pub const icmp_number_max: u32 = 255;
/// For the name of a prefix list, and for the description of an entry.
pub const prefix_list_characters_max: usize = 255;
/// The most that AWS allows without a request for more.
pub const prefix_list_max_entries: Range = .{ .min = 1, .max = 1000 };
/// The private numbers of autonomous systems with 16 bits, for a gateway of AWS.
pub const amazon_side_asn_16_bits: Range = .{ .min = 64_512, .max = 65_534 };
/// The private numbers of autonomous systems with 32 bits.
pub const amazon_side_asn_32_bits: Range = .{ .min = 4_200_000_000, .max = 4_294_967_294 };
/// For a customer gateway. CloudFormation has the numbers above 2,147,483,647 in `BgpAsnExtended`.
pub const customer_gateway_bgp_asn: Range = .{ .min = 1, .max = 4_294_967_294 };
pub const customer_gateway_device_name_characters_max: usize = 255;
pub const vpn_tunnels_per_connection: usize = 2;
/// For one connection to a virtual private gateway. AWS does not raise this quota.
pub const vpn_static_routes_max: usize = 100;
/// The largest number of each phase is also the default of AWS.
pub const vpn_phase1_lifetime_seconds: Range = .{ .min = 900, .max = 28_800 };
pub const vpn_phase2_lifetime_seconds: Range = .{ .min = 900, .max = 3_600 };
/// The largest number is half of the seconds of phase 2.
pub const vpn_rekey_margin_time_seconds_min: u32 = 60;
pub const vpn_rekey_fuzz_percentage: Range = .{ .min = 0, .max = 100 };
pub const vpn_replay_window_size: Range = .{ .min = 64, .max = 2_048 };
/// The documents of AWS give no largest number. This is the largest one that a request can hold.
pub const vpn_dpd_timeout_seconds: Range = .{ .min = 30, .max = (1 << 31) - 1 };
/// AWS says that a private zone with more VPCs needs a Route 53 Profile.
pub const hosted_zone_vpcs_max: usize = 300;
/// The limit of AWS depends on the instance type. This is the largest number that a request can hold.
pub const network_interface_device_index: Range = .{ .min = 0, .max = (1 << 31) - 1 };
/// For the name in the files. AWS allows 128 characters, and castor adds a hyphen and a digest of 64 digits.
pub const ami_name_prefix_characters_max: usize = 63;
/// For the name of a repository of Amazon ECR.
pub const ecr_repository_name_characters_min: usize = 2;
pub const ecr_repository_name_characters_max: usize = 256;
/// For the keys of Secure Boot in an AMI, in base64.
pub const uefi_data_characters_max: usize = 64_000;
/// Before the encoding in base 64.
pub const user_data_bytes_max: usize = 16 << 10;
pub const role_name_characters_max: usize = 64;
/// For the path of a role, a managed policy or an instance profile.
pub const iam_path_characters_max: usize = 512;
/// For a role and for a managed policy.
pub const iam_description_characters_max: usize = 1000;
pub const role_session_duration_seconds: Range = .{ .min = 3_600, .max = 43_200 };
/// The most that AWS allows on request. An account starts with less.
pub const role_managed_policies_max: usize = 25;
/// The size of a policy counts its JSON text without white space.
pub const managed_policy_characters_max: usize = 6_144;
/// For all the inline policies of a role together.
pub const role_policies_characters_max: usize = 10_240;
/// The most that AWS allows on request. An account starts with 2,048.
pub const assume_role_policy_characters_max: usize = 8_192;
/// For the names of instance profiles, managed policies and inline policies.
pub const iam_name_characters_max: usize = 128;
pub const oidc_provider_url_characters_max: usize = 255;
pub const oidc_client_id_characters_max: usize = 255;
pub const oidc_client_ids_max: usize = 100;
pub const oidc_thumbprints_max: usize = 5;
/// The hexadecimal digits of a SHA-1 hash.
pub const oidc_thumbprint_characters: usize = 40;
pub const saml_provider_name_characters_max: usize = 128;
/// AWS allows 10,000,000 characters. A file of castor cannot hold so many.
pub const saml_metadata_document_characters: Range = .{ .min = 1_000, .max = source_bytes_max };
pub const bucket_name_characters_min: usize = 3;
pub const bucket_name_characters_max: usize = 63;
/// For the prefix of a state in a bucket. S3 takes 1,024 bytes for a whole key.
pub const state_prefix_characters_max: usize = 256;
/// For the ID of a lifecycle rule, of a CORS rule and of a replication rule. A bucket can have 1,000 rules for its lifecycle and
/// 1,000 for its replication, as many as `list_elements_max`.
pub const bucket_rule_id_characters_max: usize = 255;
pub const cors_rules_max: usize = 100;
/// The documents of AWS give no largest number. This is the largest one that a request can hold, also for the days and for the
/// priority below.
pub const cors_max_age_seconds: Range = .{ .min = 0, .max = (1 << 31) - 1 };
pub const lifecycle_transition_days: Range = .{ .min = 0, .max = (1 << 31) - 1 };
pub const lifecycle_expiration_days: Range = .{ .min = 1, .max = (1 << 31) - 1 };
pub const lifecycle_upload_days: Range = .{ .min = 1, .max = (1 << 31) - 1 };
/// The noncurrent versions of an object that a lifecycle rule leaves as they are.
pub const lifecycle_noncurrent_versions: Range = .{ .min = 1, .max = 100 };
pub const replication_priority: Range = .{ .min = 0, .max = (1 << 31) - 1 };
/// AWS writes 50 TB. For the filters of a lifecycle rule.
pub const object_size_bytes_max: u64 = 50 << 40;
pub const object_key_bytes_max: usize = 1024;
pub const object_tags_max: usize = 10;
pub const object_lock_years: Range = .{ .min = 1, .max = 100 };
pub const object_lock_days: Range = .{ .min = 1, .max = 36_500 };
/// AWS says 20 KB.
pub const bucket_policy_bytes_max: usize = 20 << 10;
/// For a VPC and for a subnet. The shortest prefix is that of the largest network.
pub const network_prefix_length_min: u6 = 16;
pub const network_prefix_length_max: u6 = 28;
/// The /64 blocks in the /56 block that AWS gives a VPC.
pub const subnet_ipv6_cidr_block_index: Range = .{ .min = 0, .max = 255 };
/// For a load balancer and for a target group.
pub const load_balancer_name_characters_max: usize = 32;
pub const application_load_balancer_subnets_min: usize = 2;
/// For its subnets in availability zones. It needs addresses to grow.
pub const application_load_balancer_prefix_length_max: u6 = 27;
/// AWS takes no more in one request.
pub const load_balancer_attributes_max: usize = 20;
/// For the attributes of a load balancer and of a target group.
pub const attribute_key_characters_max: usize = 256;
pub const attribute_value_characters_max: usize = 1024;
pub const launch_template_name_characters_min: usize = 3;
pub const launch_template_name_characters_max: usize = 128;
pub const auto_scaling_group_name_characters_max: usize = 255;
/// AWS takes their IDs as one text of 5,000 characters. An ID has 24, and a comma separates two.
pub const auto_scaling_group_subnets_max: usize = 200;
pub const health_check_interval_seconds: Range = .{ .min = 5, .max = 300 };
pub const health_check_timeout_seconds: Range = .{ .min = 2, .max = 120 };
pub const health_check_threshold_count: Range = .{ .min = 2, .max = 10 };
pub const health_check_path_characters_max: usize = 1024;
/// castor's own limit for the text of a `matcher`. AWS documents none.
pub const matcher_characters_max: usize = 256;
/// The status codes of a healthy target behind an application load balancer.
pub const http_matcher_codes: Range = .{ .min = 200, .max = 499 };
pub const grpc_matcher_codes: Range = .{ .min = 0, .max = 99 };
/// The status codes of a healthy target behind a network load balancer.
pub const network_matcher_codes: Range = .{ .min = 200, .max = 599 };
pub const listener_rule_priority: Range = .{ .min = 1, .max = 50_000 };
pub const listener_rule_condition_values_max: usize = 3;
/// For all the conditions of a rule together.
pub const listener_rule_values_max: usize = 5;
/// The page about conditions says 5, and the page about quotas says 6.
pub const listener_rule_wildcards_max: usize = 5;
pub const listener_rule_value_characters_max: usize = 128;
/// For the name of a header and for a method.
pub const listener_rule_name_characters_max: usize = 40;
/// For the host, the path and the query of a redirect.
pub const redirect_part_characters_max: usize = 128;
pub const fixed_response_characters_max: usize = 1024;
pub const db_instance_name_characters_max: usize = 63;
/// For a subnet group and for a parameter group.
pub const db_group_name_characters_max: usize = 255;
/// The references of CloudFormation and of the API disagree. This is the number in CloudFormation, and the API has 16.
pub const postgres_master_username_characters_max: usize = 63;
/// For MySQL and for MariaDB.
pub const mysql_master_username_characters_max: usize = 16;
/// For the name of a database in PostgreSQL.
pub const postgres_db_name_characters_max: usize = 63;
/// For the name of a database in MySQL and in MariaDB.
pub const mysql_db_name_characters_max: usize = 64;
pub const db_port: Range = .{ .min = 1_150, .max = 65_535 };
pub const db_backup_retention_days: Range = .{ .min = 0, .max = 35 };
pub const secret_name_characters_max: usize = 512;
pub const secret_description_characters_max: usize = 2048;
/// For the ID, the ARN or the alias of a key of KMS.
pub const kms_key_characters_max: usize = 2048;
/// For one value of a DNS record.
pub const record_characters_max: usize = 4000;

// The limits of CoreWeave, from https://docs.coreweave.com and its Terraform provider.

/// For a VPC, for a prefix in `vpc_prefixes`, and for a cluster.
pub const coreweave_name_characters_max: usize = 30;
/// The longest prefix of an IPv6 block in `host_prefixes`.
pub const host_prefix_length_ipv6_max: u8 = 51;
pub const dns_search_domains_max: usize = 100;
pub const additional_server_sans_max: usize = 10;
pub const object_storage_bucket_name_characters_min: usize = 3;
pub const object_storage_bucket_name_characters_max: usize = 63;
/// For a bucket of CoreWeave.
pub const bucket_tags_max: usize = 10;
pub const lifecycle_rule_id_characters_max: usize = 255;
/// CoreWeave says 20 KB. castor takes the larger meaning of KB.
pub const object_storage_bucket_policy_bytes_max: usize = 20 << 10;
pub const bucket_inventories_max: usize = 1000;
/// CoreWeave allows 15. castor keeps one, `castor-name`.
pub const access_key_attributes_max: usize = 14;
/// For the name and the value of an attribute of an access key.
pub const access_key_attribute_characters_max: usize = 63;
pub const organization_access_policies_max: usize = 100;
/// For a service account, an access policy and a trust configuration.
pub const coreweave_id_characters_max: usize = 63;
pub const access_policy_rules_max: usize = 25;
pub const access_policy_rule_actions_max: usize = 100;
pub const access_policy_rule_users_max: usize = 500;
pub const access_policy_rule_groups_max: usize = 250;
pub const access_policy_rule_service_accounts_max: usize = 500;
pub const service_account_display_name_characters_max: usize = 63;
pub const trust_config_expression_characters_max: usize = 4096;
pub const trust_config_description_characters_max: usize = 2048;
pub const oidc_config_name_characters_max: usize = 255;
/// For the issuer, the audience and the description of a configuration.
pub const oidc_config_characters_max: usize = 1024;
/// For all the policy sets of a registry namespace together.
pub const registry_policy_rules_max: usize = 128;
/// For the allowed and the denied networks of a registry namespace together.
pub const registry_networks_max: usize = 128;
pub const registry_keep_newest: Range = .{ .min = 1, .max = 100 };
/// CoreWeave documents no limit for an expression of a registry. castor takes that of a trust configuration.
pub const registry_expression_characters_max: usize = 4096;
pub const inference_gateway_name_characters_max: usize = 38;
/// For the source networks of a gateway, and for the destination networks of a deployment.
pub const inference_networks_max: usize = 50;
pub const inference_header_name_characters_max: usize = 100;
pub const inference_model_name_characters_min: usize = 4;
pub const inference_model_name_characters_max: usize = 63;
pub const inference_claims_max: usize = 12;
pub const inference_priority: Range = .{ .min = 0, .max = 100 };
pub const inference_traffic_weight: Range = .{ .min = 0, .max = 1000 };
pub const inference_snapshot_identity_characters_max: usize = 128;
/// For replicas, instances and other numbers that cannot be zero.
pub const one_or_more: Range = .{ .min = 1, .max = (1 << 32) - 1 };
pub const telemetry_slug_characters_min: usize = 3;
/// For an endpoint and for a stream.
pub const telemetry_slug_characters_max: usize = 32;
pub const telemetry_pipeline_slug_characters_max: usize = 65;
pub const telemetry_display_name_characters_max: usize = 128;
pub const telemetry_url_characters_max: usize = 2048;
pub const telemetry_region_characters_max: usize = 64;
pub const telemetry_certificate_characters_max: usize = 65_536;
pub const maintenance_window_seconds: Range = .{ .min = 60, .max = 604_800 };
pub const sandbox_lifetime_seconds: Range = .{ .min = 0, .max = 2_592_000 };
pub const sandbox_source_networks_max: usize = 256;
pub const tailscale_client_id_characters_max: usize = 255;

// The limits of Redfish. Its schemas have none for these texts, so castor chooses them.

/// For the name of a service and of a computer system, which only castor uses.
pub const redfish_name_characters_max: usize = 255;
pub const redfish_username_characters_max: usize = 255;
pub const redfish_serial_number_characters_max: usize = 255;
pub const redfish_image_characters_max: usize = 2048;

// The limits of DNS.

/// RFC 1035, section 2.3.4, allows 255 bytes in a message, which are 253 characters of text.
pub const domain_name_characters_max: usize = 253;
pub const domain_label_characters_max: usize = 63;
/// The seconds that a resolver can keep a record. RFC 2181, section 8.
pub const record_ttl_seconds: Range = .{ .min = 0, .max = (1 << 31) - 1 };
/// The first number of a CAA record is one byte. RFC 8659, section 4.1.
pub const record_flags_max: u32 = 255;
/// The numbers of an MX or SRV record are two bytes.
pub const record_number_max: u32 = 65_535;
/// The characters in one pair of quotes of a TXT record. RFC 1035, section 3.3.
pub const record_string_characters_max: usize = 255;
