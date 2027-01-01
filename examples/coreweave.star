# A Kubernetes cluster at CoreWeave that trains models, with its network and a bucket for the checkpoints.

project(name = "coreweave")

zone = "US-EAST-04A"

# CoreWeave chooses the addresses of the Nodes. The internet cannot reach the services of the cluster, but the Nodes can
# download images and data.
vpc = coreweave.networking_vpc(
    name                    = "training",
    zone                    = zone,
    disable_public_services = True,
    disable_public_access   = False,
    vpc_prefixes            = [
        VpcPrefix(name = "pods", value = "10.0.0.0/13", type = "POD"),
        VpcPrefix(name = "services", value = "10.16.0.0/22", type = "SERVICE"),
        VpcPrefix(name = "load-balancers", value = "10.32.4.0/22", type = "LOAD_BALANCER"),
    ],
)

# The cluster refers to the prefixes of its VPC by their names.
coreweave.cks_cluster(
    name                   = "training",
    zone                   = zone,
    vpc                    = vpc,
    version                = "v1.38",
    pod_cidr_name          = "pods",
    service_cidr_name      = "services",
    internal_lb_cidr_names = ["load-balancers"],
    oidc                   = Oidc(
        issuer_url     = "https://login.example.com",
        client_id      = "training-cluster",
        username_claim = "email",
        groups_claim   = "groups",
    ),
)

# All organizations share the names of buckets, so choose another name.
checkpoints = coreweave.object_storage_bucket(
    name = "example-training-checkpoints",
    zone = zone,
    tags = {"team": "research"},
)
coreweave.object_storage_bucket_versioning(bucket = checkpoints, status = "Enabled")

# CoreWeave deletes a checkpoint after 30 days, and its old versions a week later. The second rule applies to every object.
coreweave.object_storage_bucket_lifecycle_configuration(
    bucket = checkpoints,
    rule   = [
        ObjectStorageLifecycleRule(
            id                            = "expire-checkpoints",
            status                        = "Enabled",
            filter                        = ObjectStorageLifecycleFilter(prefix = "checkpoints/"),
            expiration                    = ObjectStorageLifecycleExpiration(days = 30),
            noncurrent_version_expiration = ObjectStorageNoncurrentVersionExpiration(
                noncurrent_days = 7,
            ),
        ),
        ObjectStorageLifecycleRule(
            id                                = "abort-uploads",
            status                            = "Enabled",
            filter                            = ObjectStorageLifecycleFilter(),
            abort_incomplete_multipart_upload = ObjectStorageAbortIncompleteMultipartUpload(
                days_after_initiation = 7,
            ),
        ),
    ],
)

# Everyone in the organization can read the checkpoints. Without the condition, everyone on the internet could.
coreweave.object_storage_bucket_policy(
    bucket    = checkpoints,
    statement = [
        BucketPolicyStatement(
            sid       = "ReadCheckpoints",
            effect    = "Allow",
            principal = {"CW": ["*"]},
            action    = ["s3:GetObject", "s3:ListBucket"],
            resource  = [
                "arn:aws:s3:::example-training-checkpoints",
                "arn:aws:s3:::example-training-checkpoints/*",
            ],
            condition = {"StringEquals": {"cw:PrincipalOrgID": ["a1b2c3"]}},
        ),
    ],
)

# A list of the checkpoints each week, in a bucket of its own. CoreWeave writes it with an account of its own, which needs
# the access.
reports = coreweave.object_storage_bucket(name = "example-training-reports", zone = zone)
coreweave.object_storage_bucket_policy(
    bucket    = reports,
    statement = [
        BucketPolicyStatement(
            sid       = "WriteReports",
            effect    = "Allow",
            principal = {"CW": ["arn:aws:iam::static:role/static/inventory"]},
            action    = ["s3:PutObject", "s3:AbortMultipartUpload"],
            resource  = ["arn:aws:s3:::example-training-reports/*"],
        ),
    ],
)
coreweave.object_storage_bucket_inventory(
    name                     = "checkpoints",
    bucket                   = checkpoints,
    included_object_versions = "All",
    prefix                   = "checkpoints/",
    frequency                = "Weekly",
    optional_fields          = ["Size", "LastModifiedDate"],
    destination              = ObjectStorageInventoryDestination(bucket = reports, format = "CSV"),
)
