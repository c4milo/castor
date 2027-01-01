# The buckets of a site where people upload photos: one for the photos, a copy in another region, and one for the logs.

project(name = "bucket")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")
ohio = aws.region(account = production, name = "us-east-2")

# The keys that encrypt the photos, one in each region. castor cannot declare a key yet.
photos_key = "arn:aws:kms:us-east-1:222222222222:key/1234abcd-12ab-34cd-56ef-1234567890ab"
copy_key = "arn:aws:kms:us-east-2:222222222222:key/0987dcba-09fe-87dc-65ba-ab0987654321"

# The access logs. Nobody reads them after three months. S3 can write them only when the bucket has a policy for that, an
# aws.s3_bucket_policy. This file does not declare it.
logs = aws.s3_bucket(
    name            = "example-photos-logs",
    region          = virginia,
    lifecycle_rules = [LifecycleRule(id = "delete-old-logs", expiration_in_days = 90)],
)

# An upload that stops halfway leaves parts that nobody sees, and that AWS charges for.
unfinished_uploads = LifecycleRule(
    id                                = "delete-unfinished-uploads",
    abort_incomplete_multipart_upload = AbortIncompleteMultipartUpload(days_after_initiation = 7),
)

# A copy of the originals, in case the first region is lost.
copy = aws.s3_bucket(
    name              = "example-photos-copy",
    region            = ohio,
    versioning        = "Enabled",
    bucket_encryption = BucketEncryption(
        sse_algorithm      = "aws:kms",
        kms_master_key_id  = copy_key,
        bucket_key_enabled = True,
    ),
    lifecycle_rules   = [unfinished_uploads],
)

# S3 assumes this role to copy the originals. It decrypts each one with the first key, and encrypts the copy with the
# second one.
replication = aws.iam_role(
    name               = "replicate-photos",
    account            = production,
    assume_role_policy = [Statement(
        actions           = ["sts:AssumeRole"],
        principal_service = "s3.amazonaws.com",
    )],
    policies           = {
        "replicate": [
            Statement(
                actions   = ["s3:GetReplicationConfiguration", "s3:ListBucket"],
                resources = ["arn:aws:s3:::example-photos"],
            ),
            Statement(
                actions   = [
                    "s3:GetObjectVersionForReplication",
                    "s3:GetObjectVersionAcl",
                    "s3:GetObjectVersionTagging",
                    "s3:GetObjectVersionAnnotationForReplication",
                ],
                resources = ["arn:aws:s3:::example-photos/*"],
            ),
            Statement(
                actions   = ["s3:ReplicateObject", "s3:ReplicateDelete", "s3:ReplicateTags"],
                resources = ["arn:aws:s3:::example-photos-copy/*"],
            ),
            Statement(actions = ["kms:Decrypt"], resources = [photos_key]),
            # AWS also decrypts with the second key, because the bucket for the copies has a bucket key.
            Statement(actions = ["kms:Encrypt", "kms:Decrypt"], resources = [copy_key]),
        ],
    },
)

aws.s3_bucket(
    name                  = "example-photos",
    region                = virginia,
    versioning            = "Enabled",
    bucket_encryption     = BucketEncryption(
        sse_algorithm      = "aws:kms",
        kms_master_key_id  = photos_key,
        bucket_key_enabled = True,
    ),
    logging_configuration = LoggingConfiguration(
        destination_bucket = logs,
        log_file_prefix    = "photos/",
    ),
    lifecycle_rules       = [
        unfinished_uploads,
        # People look at a photo often in its first month, and seldom after that.
        LifecycleRule(
            id          = "archive-originals",
            prefix      = "originals/",
            transitions = [
                Transition(storage_class = "STANDARD_IA", transition_in_days = 30),
                Transition(storage_class = "GLACIER_IR", transition_in_days = 90),
            ],
        ),
        # The site can make a thumbnail again from the original.
        LifecycleRule(id = "delete-thumbnails", prefix = "thumbnails/", expiration_in_days = 30),
        # A person has a month to get back a photo that they deleted.
        LifecycleRule(
            id                            = "delete-old-versions",
            noncurrent_version_expiration = NoncurrentVersionExpiration(noncurrent_days = 30),
        ),
    ],
    # The page of the site sends the photos from the browser to the bucket.
    cors_rules            = [CorsRule(
        allowed_methods = ["PUT"],
        allowed_origins = ["https://photos.example.com"],
        allowed_headers = ["Content-Type"],
        max_age         = 3600,
    )],
    replication_role      = replication,
    replication_rules     = [ReplicationRule(
        priority    = 1,
        prefix      = "originals/",
        destination = ReplicationDestination(
            bucket             = copy,
            storage_class      = "GLACIER_IR",
            replica_kms_key_id = copy_key,
        ),
    )],
)
