# The buckets of a company. Each name has the team, the content and the environment, such as payments-invoices-prod.
# A team and a content can have hyphens too, so a split at each hyphen cannot tell the parts apart.

project(name = "bucket-names")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

BUCKET_NAME = r"^(?P<team>payments|data-platform)-(?P<content>[a-z0-9-]+)-(?P<environment>prod|staging)$"

# A bucket with a tag for each part of its name. In production, it keeps the old versions of its objects.
def bucket(name: str) -> S3Bucket:
    match = regex.search(BUCKET_NAME, name)
    if match == None:
        fail("%s is not a team, a content and an environment" % name)
    return aws.s3_bucket(
        name       = name,
        region     = virginia,
        versioning = "Enabled" if match.named["environment"] == "prod" else None,
        # A tag must be a string, and the type of the text of a group is `str | None`.
        tags       = {part: text for part, text in match.named.items() if text != None},
    )

bucket("payments-invoices-prod")
bucket("data-platform-click-logs-staging")
