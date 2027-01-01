# CoreWeave resources

This page has the arguments and the rules of each function in the module `coreweave`. The [README](../README.md) shows how to run a file.

Only the functions are in the module. Write a record or a type without `coreweave.`, such as `VpcPrefix` or
`CksCluster`.

castor checks and shows these resources. A file that declares one needs a [project](projects.md). `castor apply --dry-run`
lists each one as not compared, and castor sends no request to CoreWeave.

Three examples declare them:

- [examples/coreweave.star](../examples/coreweave.star) has a VPC, a Kubernetes cluster in it, and a bucket.
- [examples/coreweave_inference.star](../examples/coreweave_inference.star) has a model that CoreWeave Inference serves, a
  container registry, access for GitHub Actions, and logs that go to other servers.
- [examples/coreweave_sandbox.star](../examples/coreweave_sandbox.star) has a cluster that runs sandboxes.

## Organization and zones

A resource has a `zone`, belongs to a resource that has one, or belongs to the whole organization. CoreWeave takes your
organization from the access token. Only `coreweave.iam_service_account` and `coreweave.iam_access_policy` also need its ID,
`organization_id`, with 6 lowercase letters and digits.

```python
vpc = coreweave.networking_vpc(
    name                    = "training",
    zone                    = "US-EAST-04A",
    disable_public_services = True,
    disable_public_access   = False,
)
```

castor knows the zones from the [list of CoreWeave](https://docs.coreweave.com/platform/regions/all-availability-zones),
and which of them have AI Object Storage. It refuses any other zone. When CoreWeave opens a zone, add it to
[src/resources/coreweave/zone.zig](../src/resources/coreweave/zone.zig).

## Functions

In these tables, a `?` marks an optional argument. An argument that names another resource takes the result of its
function, and not an ID.

Most names are those of CoreWeave's
[Terraform provider](https://registry.terraform.io/providers/coreweave/coreweave/latest/docs).
[src/resources/coreweave/coreweave.zig](../src/resources/coreweave/coreweave.zig) lists the names that differ.

| Function | Arguments |
| --- | --- |
| `coreweave.networking_vpc` | `name`, `zone`, `disable_public_services`, `disable_public_access`, `host_prefixes?`, `vpc_prefixes?`, `dns?` |
| `coreweave.cks_cluster` | `name`, `zone`, `vpc`, `version`, `pod_cidr_name`, `service_cidr_name`, `internal_lb_cidr_names`, `pod_cidr_name_v6?`, `service_cidr_name_v6?`, `internal_lb_cidr_names_v6?`, `public?`, `additional_server_sans?`, `kube_api_access?`, `private_access?`, `audit_policy?`, `kubelet?`, `node_port_range?`, `oidc?`, `authn_webhook?`, `authz_webhook?`, `tailscale?`, `shared_storage_cluster?` |
| `coreweave.object_storage_bucket` | `name`, `zone`, `tags?` |
| `coreweave.object_storage_bucket_versioning` | `bucket`, `status` |
| `coreweave.object_storage_bucket_lifecycle_configuration` | `bucket`, `rule` |
| `coreweave.object_storage_bucket_policy` | `bucket`, `statement` |
| `coreweave.object_storage_bucket_settings` | `bucket`, `audit_logging_enabled?`, `capacity_cap_bytes?`, `archive_enabled?`, `archive_after_last_access_days?`, `metadata_table_enabled?` |
| `coreweave.object_storage_bucket_inventory` | `name`, `bucket`, `enabled?`, `included_object_versions`, `prefix?`, `frequency`, `optional_fields?`, `destination` |
| `coreweave.object_storage_access_key` | `name`, `duration_seconds`, `attributes?` |
| `coreweave.object_storage_organization_access_policy` | `name`, `statements` |
| `coreweave.iam_service_account` | `id`, `organization_id`, `active?`, `display_name?` |
| `coreweave.iam_access_policy` | `access_policy_id`, `organization_id`, `description?`, `rules?` |
| `coreweave.workload_federation_oidc_config` | `name`, `issuer_url`, `audience`, `active?`, `description?` |
| `coreweave.iam_service_account_oidc_trust_config` | `id`, `service_account`, `workload_federation_oidc_config`, `cel`, `description?` |
| `coreweave.container_registry_namespace` | `name`, `zone`, `storage_quota_bytes?`, `initial_access_configuration?` |
| `coreweave.container_registry_access_configuration` | `namespace`, `policy_sets`, `request_ip_acl?` |
| `coreweave.container_registry_lifecycle_policy` | `namespace`, `enabled?`, `rules` |
| `coreweave.inference_capacity_claim` | `name`, `resources` |
| `coreweave.inference_gateway` | `name`, `zones`, `auth`, `routing`, `endpoint_configuration?` |
| `coreweave.inference_deployment` | `name`, `gateways`, `disabled?`, `runtime`, `resources`, `model`, `autoscaling`, `traffic?`, `egress?`, `hot_load?`, `pd?` |
| `coreweave.inference_hot_load` | `deployment`, `identity`, `type`, `prompt_cache_policy?`, `incremental_snapshot_metadata?` |
| `coreweave.observability_telemetry_relay_endpoint_https` | `slug`, `display_name`, `endpoint`, `compression?`, `tls?` |
| `coreweave.observability_telemetry_relay_endpoint_s3` | `slug`, `display_name`, `uri`, `region` |
| `coreweave.observability_telemetry_relay_pipeline` | `slug`, `source_slug`, `endpoint_https?`, `endpoint_s3?`, `zones?` |
| `coreweave.sandbox_managed_runner` | `runner_id`, `cluster`, `runner_group_id?`, `display_name?`, `spec?`, `policy` |

These functions make the values of the arguments that are records.

Network and cluster:

| Function | Arguments |
| --- | --- |
| `HostPrefixIpam` | `prefix_length`, `gateway_address_policy?` |
| `HostPrefix` | `name`, `type`, `prefixes`, `ipam?` |
| `VpcPrefix` | `name`, `value`, `type?` |
| `DhcpDns` | `servers?`, `search_domains?` |
| `NodePortRange` | `start`, `end` |
| `Oidc` | `issuer_url`, `client_id`, `ca?`, `username_claim?`, `username_prefix?`, `groups_claim?`, `groups_prefix?`, `required_claim?`, `signing_algs?`, `admin_group_binding?` |
| `ClusterWebhook` | `server`, `ca?` |
| `ClusterTailscale` | `client_id` |
| `KubeApiPublicAccess` | `allow_cidrs`, `deny_cidrs?` |
| `KubeApiAccess` | `public` |
| `ClusterPrivateAccess` | `prefix_name_ipv4?`, `prefix_name_ipv6?` |

Object storage and access:

| Function | Arguments |
| --- | --- |
| `ObjectStorageLifecycleFilter` | `prefix?`, `tags?`, `object_size_greater_than?`, `object_size_less_than?` |
| `ObjectStorageLifecycleExpiration` | `days?`, `date?`, `expired_object_delete_marker?` |
| `ObjectStorageNoncurrentVersionExpiration` | `noncurrent_days`, `newer_noncurrent_versions?` |
| `ObjectStorageAbortIncompleteMultipartUpload` | `days_after_initiation` |
| `ObjectStorageLifecycleRule` | `id?`, `status`, `filter`, `expiration?`, `noncurrent_version_expiration?`, `abort_incomplete_multipart_upload?` |
| `BucketPolicyStatement` | `sid?`, `effect`, `principal`, `action`, `resource`, `condition?` |
| `ObjectStorageInventoryDestination` | `bucket`, `format`, `prefix?` |
| `OrganizationAccessPolicyStatement` | `name`, `effect`, `actions`, `resources`, `principals` |
| `IamAccessPolicyRule` | `actions`, `users?`, `groups?`, `service_accounts?` |

Container registry, inference and telemetry relay:

| Function | Arguments |
| --- | --- |
| `ContainerRegistryPolicyRule` | `expression` |
| `ContainerRegistryPolicySet` | `identity_selector`, `rules` |
| `ContainerRegistryRequestIpAcl` | `allow_cidrs?`, `deny_cidrs?` |
| `ContainerRegistryInitialAccessConfiguration` | `policy_sets`, `request_ip_acl?` |
| `ContainerRegistryLifecycleRule` | `regex`, `older_than?`, `keep_newest?` |
| `InferenceCapacityClaimResources` | `instance_type`, `instance_count`, `capacity_type`, `zones` |
| `InferenceCoreweaveAuth` | none |
| `InferenceWeightsAndBiasesAuth` | `enable_usage_reports?`, `enable_rate_limiting?` |
| `InferenceGatewayAuth` | `coreweave?`, `weights_and_biases?` |
| `InferenceBodyBasedRouting` | `api_type` |
| `InferenceHeaderBasedRouting` | `header_name` |
| `InferencePathBasedRouting` | none |
| `InferenceGatewayRouting` | `body_based?`, `header_based?`, `path_based?` |
| `InferenceEndpointConfiguration` | `additional_dns?`, `allowed_source_ip_ranges?`, `edge_proxy_mode?` |
| `InferenceRuntime` | `engine`, `version?`, `engine_config?`, `engine_env?` |
| `InferenceResources` | `instance_type`, `gpu_count` |
| `InferenceModel` | `name`, `bucket`, `path` |
| `InferenceAutoscaling` | `min`, `max`, `priority?`, `capacity_classes?`, `claims?`, `concurrency?` |
| `InferencePrefillAutoscaling` | `min`, `max`, `capacity_classes?`, `claims?`, `concurrency?` |
| `InferenceTraffic` | `weight` |
| `InferenceEgress` | `mode`, `allowed_destination_ip_ranges?` |
| `InferenceHotLoadSource` | `bucket`, `path_prefix?`, `transition_mode` |
| `InferencePrefillDecode` | `prefill_resources`, `prefill_autoscaling` |
| `InferenceIncrementalSnapshotMetadata` | `previous_snapshot_identity`, `compression_format`, `checksum_format` |
| `TelemetryRelayTls` | `certificate_authority_data` |

Sandbox runner:

| Function | Arguments |
| --- | --- |
| `SandboxMaintenanceWindow` | `cron`, `duration_seconds` |
| `SandboxMaintenanceExclusion` | `start_time`, `end_time`, `reason?` |
| `SandboxMaintenancePolicy` | `windows?`, `exclusions?` |
| `SandboxVolumes` | `enabled?`, `csi_driver_allowlist?` |
| `SandboxTenantMetrics` | `enabled?`, `image?` |
| `SandboxImagePull` | `policy` |
| `SandboxClusterIp` | `annotations?` |
| `SandboxLoadBalancer` | `scope`, `load_balancer_class?`, `annotations?`, `source_ranges?`, `external_traffic_policy?`, `hostname?` |
| `SandboxCustomDataPlane` | `advertised_uri`, `service_annotations?` |
| `SandboxDataPlane` | `disabled?`, `cluster_ip?`, `load_balancer?`, `custom?` |
| `SandboxToleration` | `key?`, `operator?`, `value?`, `effect?` |
| `SandboxRunnerResources` | `cpu_request?`, `memory_request?`, `cpu_limit?`, `memory_limit?` |
| `SandboxScaling` | `replicas?`, `autoscaling_enabled?`, `min_replicas?`, `max_replicas?` |
| `SandboxOverrides` | `affinity?`, `node_selector?`, `tolerations?`, `resources?`, `annotations?`, `labels?`, `args?`, `scaling?`, `cpu_runtime_class?`, `gpu_runtime_class?` |
| `SandboxRunnerSpec` | `release_channel?`, `maintenance_policy?`, `enforce_resource_limits?`, `volumes?`, `tenant_metrics?`, `image_pull?`, `data_plane?`, `overrides?` |
| `SandboxSourceIpAllowlist` | `cidrs` |
| `SandboxControlPlaneAccess` | `source_ip_allowlist?` |
| `SandboxResourceConstraints` | `max_cpu?`, `max_memory?`, `min_cpu?`, `min_memory?`, `default_cpu?`, `default_memory?`, `cpu_ceiling?`, `memory_ceiling?`, `max_gpu_count?`, `require_limits?` |
| `SandboxImageConstraints` | `allowed_registries?`, `allowed_images?` |
| `SandboxRuntimeClassMapping` | `runtime_class`, `kubernetes_runtime_class_name?`, `node_default?` |
| `SandboxSecurityConstraints` | `allow_privileged?`, `allowed_capabilities?`, `allowed_seccomp_profiles?`, `allowed_runtime_classes?`, `default_cpu_runtime_class?`, `default_gpu_runtime_class?`, `runtime_class_mappings?` |
| `SandboxInstanceConstraints` | `allowed_instance_types` |
| `SandboxLifecycleConstraints` | `default_lifetime_seconds` |
| `SandboxMetadataConstraints` | `denied_annotation_prefixes?`, `max_annotation_count?` |
| `SandboxVolumeConstraints` | `max_size` |
| `SandboxConstraints` | `resources?`, `image?`, `network?`, `security?`, `instance?`, `lifecycle?`, `metadata?`, `volumes?` |
| `SandboxPolicy` | `display_name?`, `control_plane_access?`, `constraints?` |
| `SandboxPort` | `port`, `end_port?`, `protocol?` |
| `SandboxCidr` | `cidr`, `cidr_except?` |
| `SandboxSelector` | `pod_labels`, `namespace_labels?` |
| `SandboxEgressRule` | `any?`, `cidr?`, `tenant?`, `selector?`, `https_hostname?`, `https_hostname_except?`, `ports?` |
| `SandboxIngressRule` | `any?`, `cidr?`, `tenant?`, `ports?` |
| `SandboxNetworkConstraints` | `allowed_egress?`, `default_egress?`, `allowed_ingress?`, `default_ingress?`, `deny_https_hostname_rules?`, `dns_egress?` |

## Defaults and required arguments

castor differs from the defaults of CoreWeave in these cases:

- `coreweave.networking_vpc` needs `disable_public_services` and `disable_public_access`. Without them, CoreWeave lets the
  internet reach the public addresses that the Nodes announce, and lets the VPC reach the internet.
- `ObjectStorageLifecycleRule` needs `filter`. Without one, a rule applies to every object in the bucket. Write
  `ObjectStorageLifecycleFilter()` if you want that.
- `NodePortRange` needs both `start` and `end`.
- `KubeApiPublicAccess` needs `allow_cidrs`. Write `[]` if every network can reach the Kubernetes API server.
- `coreweave.container_registry_access_configuration` needs `policy_sets`. Write `{}` if nobody can use the namespace.
- `SandboxSourceIpAllowlist` needs `cidrs`. Write `[]` to refuse every client on the internet.
- `SandboxLoadBalancer` needs `scope`. CoreWeave does not document its default, and the internet can reach a public one.

Three resources take clients from every network unless you list the networks: an inference gateway without
`allowed_source_ip_ranges`, a registry namespace without `request_ip_acl`, and a sandbox runner without
`source_ip_allowlist`. CoreWeave still checks the login of each client.

For `active` of a service account and of an OIDC configuration, and for each argument of
`coreweave.object_storage_bucket_settings`, castor has no default. Without a value, castor leaves the setting as it is.

## Names

All organizations share the names of buckets, so two buckets cannot have the same `name`. CoreWeave also needs a different
name for each gateway, access policy, endpoint and pipeline, and for each runner.

castor finds a resource by its name. It refuses two of these resources with the same name, although CoreWeave does not
document such a rule: VPCs, clusters and registry namespaces in one zone, capacity claims, deployments, OIDC configurations
and access keys.

A bucket has at most one versioning, one lifecycle configuration, one policy and one settings. A registry namespace has at
most one access configuration and one lifecycle policy.

## Secrets

No argument takes a secret, because each person who can read the files could read it too. castor leaves these arguments of
the Terraform provider out:

- `credentials` of both telemetry endpoints. An S3 endpoint needs them, so you must give them to CoreWeave yourself.
- `api_key` and `server_url` of the Weights & Biases login of a gateway.
- `spec.overrides.env` and `policy.base` of a sandbox runner.

castor refuses them. When it prints the line with the mistake, it hides the strings of a statement that has `credentials`
or `api_key`, `env` in `SandboxOverrides`, or `base` in `SandboxPolicy`.

Do not put a secret in `engine_env` of an `InferenceRuntime` either. `castor show` and `castor apply --dry-run --json`
print each value, unless you mask it, as in `engine_env = {"VLLM_LOGGING_LEVEL": mask("DEBUG")}`. A
[masked value](functions.md#keep-a-value-out-of-the-output) is still in the file, in git and at CoreWeave.

CoreWeave gives the secret of an access key only when it creates the key.

## VPC

- The name of a VPC, and of each prefix in `vpc_prefixes`, has 30 characters or fewer.
- `vpc_prefixes` holds the blocks for the workloads. Each one has a different name and is outside `100.64.0.0/10`. Its
  `type` is `POD`, `SERVICE`, `LOAD_BALANCER` or `PRIVATE_ACCESS`.
- `host_prefixes` holds the blocks for the Nodes. Without it, CoreWeave uses the default block of the zone. CoreWeave cannot
  change the host prefixes of a VPC later.
- Exactly one host prefix has the `type` `PRIMARY`. The others are `ROUTED` or `ATTACHED`, and have blocks of only one IP
  version.
- An IPv6 block of a host prefix is `/51` or larger.
- `ipam` sets the length of the prefix that each Node gets. A `PRIMARY` host prefix takes none. Only an `ATTACHED` one takes
  `gateway_address_policy`, which is `FIRST_IP`, `LAST_IP`, or for IPv6 also `EUI64`.
- `dns` has the servers and up to 100 search domains that DHCP gives to the Nodes.

## Cluster

A cluster refers to the prefixes of its VPC by their names:

```python
coreweave.cks_cluster(
    name                   = "training",
    zone                   = "US-EAST-04A",
    vpc                    = vpc,
    version                = "v1.38",
    pod_cidr_name          = "pods",
    service_cidr_name      = "services",
    internal_lb_cidr_names = ["load-balancers"],
)
```

- The cluster and its VPC are in the same zone.
- Each name is that of a prefix in `vpc_prefixes`. The Pods, the Services and the internal load balancers cannot share a
  prefix. The arguments that end in `_v6` take IPv6 prefixes, and the others take IPv4 prefixes. The three arguments for
  IPv6 need each other.
- `version` is a minor version, such as `v1.38`. castor does not check whether CoreWeave still offers it.
- `public` is `False` by default. With `True`, the internet can reach the Kubernetes API server.
- `audit_policy` and each `ca` are texts in base 64.
- `kube_api_access` opens the Kubernetes API server to the internet a second way, without the login of CoreWeave. The
  networks in `deny_cidrs` win over those in `allow_cidrs`. `public` does not change it.
- `private_access` names one prefix for IPv4, one for IPv6, or both. Their `type` is `PRIVATE_ACCESS`.
- `kubelet` is the JSON of an object with settings of the kubelet. castor checks the JSON, but not the settings.
- `shared_storage_cluster` is another cluster, whose storage this one uses too.
- `tailscale` has the client ID of a federated identity at Tailscale.

CoreWeave must enable `kube_api_access`, `private_access` and `shared_storage_cluster` for your organization.

## Object storage

- The name of a bucket has 3 to 63 lowercase letters, digits and hyphens. CoreWeave reserves some names, such as those that
  start with `cw-`.
- A bucket has 10 tags or fewer.
- `status` of a versioning is `"Enabled"` or `"Suspended"`.

### Lifecycle configuration

> [!CAUTION]
> A lifecycle rule deletes objects. A statement in the policy of the bucket that denies `s3:DeleteObject` does not stop it.

- A configuration has up to 1000 rules, and each `id` is different. Each rule has one action or more.
- An object must match every field of the `filter`. The sizes are in bytes, and the rule leaves out an object of exactly
  that size.
- castor refuses an empty `prefix`, because it matches every object.
- `expiration` has `days`, a `date` such as `"2027-01-01T00:00:00Z"`, or `expired_object_delete_marker`. The last one takes
  neither of the others beside it. A rule with a `date` also deletes the objects that you write after it.
- In a bucket with versioning, `expiration` keeps the old version of an object. To delete that too, add
  `noncurrent_version_expiration`.

### Bucket policy

```python
coreweave.object_storage_bucket_policy(
    bucket    = checkpoints,
    statement = [
        BucketPolicyStatement(
            effect    = "Allow",
            principal = {"CW": ["*"]},
            action    = ["s3:GetObject"],
            resource  = ["arn:aws:s3:::example-training-checkpoints/*"],
            condition = {"StringEquals": {"cw:PrincipalOrgID": ["a1b2c3"]}},
        ),
    ],
)
```

- `principal` is a dict with the keys `CW`, for users of CoreWeave's console, and `AWS`, for those of a SAML provider. A
  value is `"*"`, or an ARN whose last part starts with `coreweave/`, `saml/` or `role/`.
- castor refuses a statement that allows `"*"` without a `condition`, because it can open the bucket to everyone on the
  internet. castor does not check whether the condition is strict enough. CoreWeave recommends `cw:PrincipalOrgID`.
- An `action` is `"*"` or starts with `s3:`.
- `condition` is a dict from an operator to condition keys, and from each key to a list of values. castor checks the
  operator, but not the key.
- Each `sid` is different. The JSON of the policy has 20 KB or less.

### Settings and inventory

- `archive_enabled = True` needs `archive_after_last_access_days`, and the other way round.
- `capacity_cap_bytes` limits the storage class STANDARD. `0` refuses each new object of that class.
- An inventory writes a report to the bucket in `destination`. The policy of that bucket must let the account
  `arn:aws:iam::static:role/static/inventory` write. [examples/coreweave.star](../examples/coreweave.star) has such a policy.
- A bucket has 1000 inventories or fewer.

### Access key

- `duration_seconds` is the time until the key expires. `0` makes a key that never expires.
- CoreWeave has no name for a key. castor keeps `name` in an attribute of the key, `castor-name`.
- A key has up to 14 other `attributes`, which policies can test. A name cannot start with `cw-`, `role`, `groups` or
  `castor-`.

### Organization access policy

It applies to all the buckets of the organization, and an organization has 100 such policies or fewer.

- `actions` start with `s3:` or `cwobject:`.
- `resources` are names such as `files` and `files/*`, and no ARNs. An action that is not for one bucket, such as
  `cwobject:CreateAccessKey`, needs `["*"]`.
- `principals` are `*`, `coreweave/<user>` or `role/<name>`.

## Access

- The ID of a service account, an access policy or a trust configuration has 1 to 63 lowercase letters, digits and hyphens,
  and starts with a letter.
- An access policy has up to 25 rules. A rule has up to 100 actions, 500 users, 250 groups and 500 service accounts.
- A user is `organizations/<organization>/users/<user>`, and a group is `organizations/<organization>/groups/<group>`. A
  service account of a rule is in the organization of the policy.
- `coreweave.workload_federation_oidc_config` makes CoreWeave trust an issuer of tokens. Its `issuer_url` starts with
  `https://`, except for an issuer on the same computer.
- `coreweave.iam_service_account_oidc_trust_config` lets a token of that issuer stand for a service account. `cel` says which
  tokens. castor does not check the expression.

> [!CAUTION]
> A `cel` that is true for every token lets everyone with an account at the issuer act as the service account. Test the
> repository, and the branch too.

## Container registry

- `policy_sets` is a dict from an ID to a `ContainerRegistryPolicySet`, and `rules` in it is a dict from an ID to a rule. All
  the sets together have 128 rules or fewer.
- `expression` of a rule is in CEL. castor does not check it.
- `request_ip_acl` limits the networks of the clients. It has 128 networks or fewer, and gives access to nobody by itself.
  Write each IPv6 network in its canonical form, such as `2001:db8::/32`: CoreWeave refuses another spelling.
- `initial_access_configuration` acts only when CoreWeave creates the namespace. Later, use
  `coreweave.container_registry_access_configuration`.
- A lifecycle policy deletes images, but only with `enabled = True`. Each rule has `older_than`, such as `"2592000s"`,
  `keep_newest` from 1 to 100, or both. `regex` is in the syntax of RE2, and castor does not check it.

## Inference

- The name of a claim, a gateway or a deployment has letters, digits and hyphens. That of a gateway has 38 characters or
  fewer, and the others have 63 or fewer.
- A capacity claim has exactly one zone.
- `auth` of a gateway has exactly one of `coreweave` and `weights_and_biases`. `routing` has exactly one of `body_based`,
  `header_based` and `path_based`. Those without arguments are written `InferenceCoreweaveAuth()` and
  `InferencePathBasedRouting()`.
- `min` and `max` of the autoscaling are 1 or more, and `max` is not less than `min`. With `claims`, the list
  `capacity_classes` is empty or has `CAPACITY_CLASS_RESERVED`.
- `gpu_count` is 1, 2, 4, 8, 16, 32 or 64.
- `egress` needs networks with `MODE_ALLOW_LIST`, and takes none with `MODE_OPEN` or `MODE_CLOSED`.
- `pd` runs the prefill apart from the decode. Only the engine `dynamo-vllm` takes it.
- `coreweave.inference_hot_load` loads a snapshot, once, into a deployment that has `hot_load`. A snapshot of
  the type `SNAPSHOT_TYPE_INCREMENTAL` needs `incremental_snapshot_metadata`.

## Telemetry relay

- A pipeline sends one stream, such as `logs-customer-cluster`, to exactly one of `endpoint_https` and `endpoint_s3`. Without
  `zones`, it sends the telemetry of every zone.
- A `slug` has 3 to 32 letters, digits and hyphens, and that of a pipeline has up to 65. An endpoint of one type cannot have
  the slug of one of the other type.
- `endpoint` starts with `https://`, and `uri` starts with `s3://`.

## Sandbox runner

A runner is in the zone of its `cluster`. `policy` says what its sandboxes can do. `SandboxPolicy()` limits nothing.

- `data_plane` has exactly one of `disabled = True`, `cluster_ip`, `load_balancer` and `custom`.
- A window of `maintenance_policy` starts when `cron` matches, and has 60 to 604800 seconds.
- `affinity` is the JSON of an object.
- Without `source_ip_allowlist`, every client on the internet can send requests. No network in the list can be in another one.
  The networks in it, and `cidr` of a `SandboxCidr`, need the canonical form for IPv6, as with `request_ip_acl`.
- A network rule names exactly one peer. For egress, it is `any = True`, `cidr`, `tenant`, `selector` or `https_hostname`. For
  ingress, it is one of the first three. Only `allowed_egress` takes `https_hostname`.
- An empty `allowed_egress`, `allowed_ingress`, `allowed_registries` or `allowed_images` allows everything, also when a list
  comprehension gives no element.
- `end_port` is the last port of a range. Leave it out for one port. castor refuses `0`.
- `runtime_class_mappings` replaces `allowed_runtime_classes`, `default_cpu_runtime_class` and `default_gpu_runtime_class`.

## What castor does not check

CoreWeave's public documents do not state these rules, or two documents differ, so castor accepts any value:

- The size of an IPv4 block in `host_prefixes`. One page has a minimum for each zone, and the Terraform provider accepts any
  size outside of SUNK clusters.
- The characters of a `sid`. The documents allow only letters and digits, but the examples of the Terraform provider have
  hyphens.
- Blocks that overlap in one VPC. CoreWeave advises against them.
  [`cidr_overlaps`](functions.md#compare-blocks) finds them.
- The lengths of the keys and values of tags, and the smallest number of days in a lifecycle rule.
- An `expiration` with both `days` and `date`. The documents name them as two choices, and do not say what both do.
- The names in `signing_algs`, other than that they are not empty.
- The name of a registry namespace, other than that it is not empty.
- Instance types, engines and their settings, and the streams of the telemetry relay.
- The actions in an access policy.

These rules are stricter than those of CoreWeave:

- A time is in UTC and ends in `Z`.
- `older_than` is in whole seconds.
- An expression of the registry has 4096 characters or fewer.
- Each list has 1000 elements or fewer. For `allow_cidrs` and `deny_cidrs` of a cluster, CoreWeave takes 1024.

## Not covered

castor has a function for each resource of the Terraform provider, at the commit `e796728`. It has no function
for its data sources, and no argument for these parts:

- Secrets. [Secrets](#secrets) has the list.
- Arguments that CoreWeave replaced: `host_prefix` of a VPC, the capacity class `CAPACITY_CLASS_ON_DEMAND`, the identity
  selector `COREWEAVE_KUBERNETES`, and `deny_dns`, `dns_name` and `dns_name_except` of a sandbox runner.
- `timeouts` and `force_destroy`, which control Terraform.
- Lifecycle rule: `transition` and `noncurrent_version_transition`. CoreWeave does not support such actions.
- Bucket policy: `NotPrincipal`, `NotAction` and `NotResource`.
- Pipeline: `enabled`. CoreWeave refuses `False`.
- Sandbox runner: `volumes.allowed_media`. The public documents do not list its values.
