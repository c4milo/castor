//! The resources of CoreWeave that a file can declare. Each one is a Zig struct, whose fields are the named
//! arguments of a function in the module `coreweave`. The function has the name of its field in `Resource`.
//!
//! The names are those of CoreWeave's Terraform provider, https://github.com/coreweave/terraform-provider-coreweave. An
//! argument with the ID or the name of another resource takes the resource itself. These names differ:
//!
//! - The type of a resource has the name of its function without `coreweave.`, such as `NetworkingVpc`. `Vpc` is that of AWS.
//! - VPC: `disable_public_services` is a field of `ingress`, `disable_public_access` one of `egress`, and `dns` one of
//!   `dhcp`. castor has no deprecated `host_prefix`.
//! - Cluster: `vpc` is `vpc_id`.
//! - Bucket versioning: `status` is a field of `versioning_configuration`.
//! - Lifecycle filter: `tags` is `tag`, or `tags` in `and`. castor has no `and`, which is a word of Starlark. A filter with
//!   several fields means the same.
//! - Bucket policy: `statement` is that of the data source `coreweave_object_storage_bucket_policy_document`, and castor
//!   writes the JSON of `policy`. A condition key has a list of values.
//! - Bucket inventory: `prefix` is a field of `filter`, `frequency` one of `schedule`, and `destination` has the fields of
//!   its `bucket`, whose `bucket_arn` is `bucket`.
//! - Access key: `name` is castor's own.
//! - Trust configuration: the organization is that of `service_account`.
//! - Inference deployment: `gateways` is `gateway_ids`.
//! - Telemetry pipeline: `endpoint_https` or `endpoint_s3` is `destination_slug`, and `zones` is `zone_slugs`.
//! - Sandbox runner: the zone is that of `cluster`. In a network rule, `cidr_except` is the field `except` of `cidr`, which
//!   is a word of Starlark.
const alondra = @import("alondra");
const bucket_policy = @import("bucket_policy.zig");
const bucket_settings = @import("bucket_settings.zig");
const cluster = @import("cluster.zig");
const container_registry = @import("container_registry.zig");
const iam = @import("iam.zig");
const inference = @import("inference.zig");
const inference_deployment = @import("inference_deployment.zig");
const network = @import("network.zig");
const object_storage = @import("object_storage.zig");
const resource = @import("../resource.zig");
const resource_list = @import("../resource_list.zig");
const sandbox = @import("sandbox.zig");
const sandbox_network = @import("sandbox_network.zig");
const sandbox_policy = @import("sandbox_policy.zig");
const storage_access = @import("storage_access.zig");
const telemetry_relay = @import("telemetry_relay.zig");
const zone = @import("zone.zig");

/// One declared resource of CoreWeave. The name of the field is the name of the function in the module `coreweave`.
pub const Resource = union(enum) {
    networking_vpc: network.NetworkingVpc,
    cks_cluster: cluster.CksCluster,
    object_storage_bucket: object_storage.ObjectStorageBucket,
    object_storage_bucket_versioning: object_storage.ObjectStorageBucketVersioning,
    object_storage_bucket_lifecycle_configuration: object_storage.ObjectStorageBucketLifecycleConfiguration,
    object_storage_bucket_policy: bucket_policy.ObjectStorageBucketPolicy,
    object_storage_bucket_settings: bucket_settings.ObjectStorageBucketSettings,
    object_storage_bucket_inventory: bucket_settings.ObjectStorageBucketInventory,
    object_storage_access_key: storage_access.ObjectStorageAccessKey,
    object_storage_organization_access_policy: storage_access.ObjectStorageOrganizationAccessPolicy,
    iam_service_account: iam.IamServiceAccount,
    iam_access_policy: iam.IamAccessPolicy,
    workload_federation_oidc_config: iam.WorkloadFederationOidcConfig,
    iam_service_account_oidc_trust_config: iam.IamServiceAccountOidcTrustConfig,
    container_registry_namespace: container_registry.ContainerRegistryNamespace,
    container_registry_access_configuration: container_registry.ContainerRegistryAccessConfiguration,
    container_registry_lifecycle_policy: container_registry.ContainerRegistryLifecyclePolicy,
    inference_capacity_claim: inference.InferenceCapacityClaim,
    inference_gateway: inference.InferenceGateway,
    inference_deployment: inference_deployment.InferenceDeployment,
    inference_hot_load: inference_deployment.InferenceHotLoad,
    observability_telemetry_relay_endpoint_https: telemetry_relay.ObservabilityTelemetryRelayEndpointHttps,
    observability_telemetry_relay_endpoint_s3: telemetry_relay.ObservabilityTelemetryRelayEndpointS3,
    observability_telemetry_relay_pipeline: telemetry_relay.ObservabilityTelemetryRelayPipeline,
    sandbox_managed_runner: sandbox.SandboxManagedRunner,
};

/// The types that a file makes values of, or names in an annotation, besides the resources.
const value_types = .{
    zone.AvailabilityZone,
    network.HostPrefixType,
    network.GatewayAddressPolicy,
    network.HostPrefixIpam,
    network.HostPrefix,
    network.VpcPrefixType,
    network.VpcPrefix,
    network.DhcpDns,
    cluster.NodePortRange,
    cluster.Oidc,
    cluster.ClusterWebhook,
    object_storage.ObjectStorageVersioningStatus,
    object_storage.ObjectStorageLifecycleFilter,
    object_storage.ObjectStorageLifecycleExpiration,
    object_storage.ObjectStorageNoncurrentVersionExpiration,
    object_storage.ObjectStorageAbortIncompleteMultipartUpload,
    object_storage.ObjectStorageLifecycleRuleStatus,
    object_storage.ObjectStorageLifecycleRule,
    bucket_policy.ObjectStoragePolicyEffect,
    bucket_policy.BucketPolicyStatement,
    cluster.ClusterTailscale,
    cluster.KubeApiPublicAccess,
    cluster.KubeApiAccess,
    cluster.ClusterPrivateAccess,
    bucket_settings.ObjectStorageInventoryVersions,
    bucket_settings.ObjectStorageInventoryFrequency,
    bucket_settings.ObjectStorageInventoryFormat,
    bucket_settings.ObjectStorageInventoryField,
    bucket_settings.ObjectStorageInventoryDestination,
    storage_access.OrganizationAccessPolicyStatement,
    iam.IamAccessPolicyRule,
    container_registry.ContainerRegistryIdentitySelector,
    container_registry.ContainerRegistryPolicyRule,
    container_registry.ContainerRegistryPolicySet,
    container_registry.ContainerRegistryRequestIpAcl,
    container_registry.ContainerRegistryInitialAccessConfiguration,
    container_registry.ContainerRegistryLifecycleRule,
    inference.InferenceCapacityType,
    inference.InferenceCapacityClaimResources,
    inference.InferenceCoreweaveAuth,
    inference.InferenceWeightsAndBiasesAuth,
    inference.InferenceGatewayAuth,
    inference.InferenceApiType,
    inference.InferenceBodyBasedRouting,
    inference.InferenceHeaderBasedRouting,
    inference.InferencePathBasedRouting,
    inference.InferenceGatewayRouting,
    inference.InferenceEdgeProxyMode,
    inference.InferenceEndpointConfiguration,
    inference_deployment.InferenceRuntime,
    inference_deployment.InferenceResources,
    inference_deployment.InferenceModel,
    inference_deployment.InferenceCapacityClass,
    inference_deployment.InferenceAutoscaling,
    inference_deployment.InferencePrefillAutoscaling,
    inference_deployment.InferenceTraffic,
    inference_deployment.InferenceEgressMode,
    inference_deployment.InferenceEgress,
    inference_deployment.InferenceTransitionMode,
    inference_deployment.InferenceHotLoadSource,
    inference_deployment.InferencePrefillDecode,
    inference_deployment.InferenceSnapshotType,
    inference_deployment.InferencePromptCachePolicy,
    inference_deployment.InferenceCompressionFormat,
    inference_deployment.InferenceChecksumFormat,
    inference_deployment.InferenceIncrementalSnapshotMetadata,
    telemetry_relay.TelemetryRelayCompression,
    telemetry_relay.TelemetryRelayTls,
    sandbox.SandboxReleaseChannel,
    sandbox.SandboxMaintenanceWindow,
    sandbox.SandboxMaintenanceExclusion,
    sandbox.SandboxMaintenancePolicy,
    sandbox.SandboxVolumes,
    sandbox.SandboxTenantMetrics,
    sandbox.SandboxImagePullPolicy,
    sandbox.SandboxImagePull,
    sandbox.SandboxClusterIp,
    sandbox.SandboxLoadBalancerScope,
    sandbox.SandboxExternalTrafficPolicy,
    sandbox.SandboxLoadBalancer,
    sandbox.SandboxCustomDataPlane,
    sandbox.SandboxDataPlane,
    sandbox.SandboxTolerationOperator,
    sandbox.SandboxTaintEffect,
    sandbox.SandboxToleration,
    sandbox.SandboxRunnerResources,
    sandbox.SandboxScaling,
    sandbox.SandboxOverrides,
    sandbox.SandboxRunnerSpec,
    sandbox_policy.SandboxSourceIpAllowlist,
    sandbox_policy.SandboxControlPlaneAccess,
    sandbox_policy.SandboxResourceConstraints,
    sandbox_policy.SandboxImageConstraints,
    sandbox_policy.SandboxRuntimeClass,
    sandbox_policy.SandboxRuntimeClassMapping,
    sandbox_policy.SandboxSecurityConstraints,
    sandbox_policy.SandboxInstanceConstraints,
    sandbox_policy.SandboxLifecycleConstraints,
    sandbox_policy.SandboxMetadataConstraints,
    sandbox_policy.SandboxVolumeConstraints,
    sandbox_policy.SandboxConstraints,
    sandbox_policy.SandboxPolicy,
    sandbox_network.SandboxProtocol,
    sandbox_network.SandboxPort,
    sandbox_network.SandboxCidr,
    sandbox_network.SandboxTenantScope,
    sandbox_network.SandboxSelector,
    sandbox_network.SandboxEgressRule,
    sandbox_network.SandboxIngressRule,
    sandbox_network.SandboxDnsEgressMode,
    sandbox_network.SandboxNetworkConstraints,
};

/// The members of the module `coreweave`.
const functions: resource.WithDeclarations(.{}, .coreweave, null) = .{};

/// Gives the files every function and type of CoreWeave. The functions add to `resources`, which must not move.
pub fn define(evaluator: *alondra.Evaluator, resources: *resource_list.ResourceList) alondra.Error!void {
    inline for (value_types) |Type| try evaluator.define_type(Type);
    try resource.define_types(evaluator, Resource);
    try evaluator.define("coreweave", try alondra.create_module(evaluator, "coreweave", resources, functions));
}
