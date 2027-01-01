# A model that CoreWeave Inference serves, the images that a workflow of GitHub Actions can pull, and the logs of the clusters.

project(name = "coreweave-inference")

zone = "US-EAST-04A"
organization_id = "a1b2c3"

# The files of the model. All organizations share the names of buckets, so choose another name.
models = coreweave.object_storage_bucket(name = "example-models", zone = zone)
snapshots = coreweave.object_storage_bucket(name = "example-model-snapshots", zone = zone)

# The audit logs say who read a model. A file that nobody reads for 90 days goes to a cheaper storage class.
coreweave.object_storage_bucket_settings(
    bucket                         = models,
    audit_logging_enabled          = True,
    archive_enabled                = True,
    archive_after_last_access_days = 90,
)

# The people of one group of the identity provider can use the two buckets, and create keys for them.
coreweave.object_storage_organization_access_policy(
    name       = "model-builders",
    statements = [
        OrganizationAccessPolicyStatement(
            name       = "use-models",
            effect     = "Allow",
            actions    = ["s3:*"],
            resources  = [
                name
                for bucket in ["example-models", "example-model-snapshots"]
                for name in [bucket, bucket + "/*"]
            ],
            principals = ["role/ModelBuilders"],
        ),
        OrganizationAccessPolicyStatement(
            name       = "create-keys",
            effect     = "Allow",
            actions    = ["cwobject:CreateAccessKey"],
            resources  = ["*"],
            principals = ["role/ModelBuilders"],
        ),
    ],
)

# A key that expires after 12 hours.
coreweave.object_storage_access_key(
    name             = "model-upload",
    duration_seconds = 43200,
    attributes       = {"team": "models"},
)

# Two instances that no other work can take.
claim = coreweave.inference_capacity_claim(
    name      = "chat",
    resources = InferenceCapacityClaimResources(
        instance_type  = "h100-80gb-sxm5",
        instance_count = 2,
        capacity_type  = "CAPACITY_TYPE_MANAGED",
        zones          = [zone],
    ),
)

# Clients send the access tokens of CoreWeave, and the name of the model in the body.
gateway = coreweave.inference_gateway(
    name                   = "chat",
    zones                  = [zone],
    auth                   = InferenceGatewayAuth(coreweave = InferenceCoreweaveAuth()),
    routing                = InferenceGatewayRouting(
        body_based = InferenceBodyBasedRouting(api_type = "API_TYPE_OPENAI"),
    ),
    endpoint_configuration = InferenceEndpointConfiguration(
        allowed_source_ip_ranges = ["203.0.113.0/24"],
    ),
)

# The model can send nothing out.
chat = coreweave.inference_deployment(
    name        = "chat",
    gateways    = [gateway],
    runtime     = InferenceRuntime(
        engine        = "dynamo-vllm",
        engine_config = {"max-model-len": "8192"},
    ),
    resources   = InferenceResources(instance_type = "H100_80GB_SXM5", gpu_count = 1),
    model       = InferenceModel(name = "example/chat-8b", bucket = models, path = "chat-8b"),
    autoscaling = InferenceAutoscaling(
        min              = 1,
        max              = 4,
        capacity_classes = ["CAPACITY_CLASS_RESERVED", "CAPACITY_CLASS_PREEMPTIBLE"],
        claims           = [claim],
        concurrency      = 16,
    ),
    egress      = InferenceEgress(mode = "MODE_CLOSED"),
    hot_load    = InferenceHotLoadSource(
        bucket          = snapshots,
        path_prefix     = "chat-8b",
        transition_mode = "TRANSITION_MODE_ASYNC",
    ),
)

# Loads the files in chat-8b/v2 of the bucket into the replicas that run.
coreweave.inference_hot_load(
    deployment = chat,
    identity   = "v2",
    type       = "SNAPSHOT_TYPE_FULL",
)

# The tokens of GitHub Actions stand for the service account, but only for one branch of one repository.
puller = coreweave.iam_service_account(
    id              = "image-puller",
    organization_id = organization_id,
    display_name    = "Pulls images in GitHub Actions",
)
github = coreweave.workload_federation_oidc_config(
    name       = "github-actions",
    issuer_url = "https://token.actions.githubusercontent.com",
    audience   = "https://api.coreweave.com",
)
coreweave.iam_service_account_oidc_trust_config(
    id = "main-branch",
    service_account = puller,
    workload_federation_oidc_config = github,
    cel = 'token.repository == "example/chat" && token.ref == "refs/heads/main"',
)
coreweave.iam_access_policy(
    access_policy_id = "image-pullers",
    organization_id  = organization_id,
    description      = "Reads the images of the registry",
    rules            = [
        IamAccessPolicyRule(actions = ["read_registry_content"], service_accounts = [puller]),
    ],
)

images = coreweave.container_registry_namespace(
    name                         = "example-images",
    zone                         = zone,
    storage_quota_bytes          = 100 << 30,
    initial_access_configuration = ContainerRegistryInitialAccessConfiguration(policy_sets = {}),
)

def all_of(*conditions: str) -> str:
    return " && ".join(conditions)

coreweave.container_registry_access_configuration(
    namespace   = images,
    policy_sets = {
        "readers": ContainerRegistryPolicySet(
            identity_selector = "COREWEAVE",
            rules             = {
                "pull": ContainerRegistryPolicyRule(
                    expression = all_of(
                        'identity["org_id"] == "' + organization_id + '"',
                        '"read_registry_content" in identity["roles"]',
                        'request["type"] == "repository"',
                        'request["action"] == "pull"',
                    ),
                ),
            },
        ),
    },
)

# The newest 10 images of ci/ stay. CoreWeave deletes each other one that is older than 30 days.
coreweave.container_registry_lifecycle_policy(
    namespace = images,
    enabled   = True,
    rules     = {
        "expire-ci": ContainerRegistryLifecycleRule(
            regex       = "ci/.*",
            older_than  = "2592000s",
            keep_newest = 10,
        ),
    },
)

# The logs of the clusters go to a server for searches, and to a bucket that keeps them.
search = coreweave.observability_telemetry_relay_endpoint_https(
    slug         = "log-search",
    display_name = "Log search",
    endpoint     = "https://logs.example.com/ingest",
    compression  = "COMPRESSION_TYPE_GZIP",
)
archive = coreweave.observability_telemetry_relay_endpoint_s3(
    slug         = "log-archive",
    display_name = "Log archive",
    uri          = "s3://example-log-archive/coreweave/",
    region       = "us-east-1",
)
coreweave.observability_telemetry_relay_pipeline(
    slug           = "logs-to-search",
    source_slug    = "logs-customer-cluster",
    endpoint_https = search,
)
coreweave.observability_telemetry_relay_pipeline(
    slug        = "logs-to-archive",
    source_slug = "logs-customer-cluster",
    endpoint_s3 = archive,
)
