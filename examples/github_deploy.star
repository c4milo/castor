# A role that GitHub Actions assumes to deploy a website to a bucket. GitHub keeps no AWS access key.

project(name = "github-deploy")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

website = aws.s3_bucket(name = "example-website", region = virginia, versioning = "Enabled")

# GitHub signs a token for each job. AWS checks the signature with the keys that this URL gives.
github = aws.iam_oidc_provider(
    name           = "github",
    account        = production,
    url            = "https://token.actions.githubusercontent.com",
    client_id_list = ["sts.amazonaws.com"],
)

# Only the branch main of one repository can assume the role. The numbers are the IDs of the organization and of the
# repository, so a new owner of either name gets no access.
deploy = aws.iam_role(
    name                 = "website",
    account              = production,
    path                 = "/deploy/",
    description          = "GitHub Actions deploys the website with this role",
    max_session_duration = 3600,
    assume_role_policy   = [Statement(
        actions    = ["sts:AssumeRoleWithWebIdentity"],
        principals = [Principal(oidc_provider = github)],
        conditions = {
            "StringEquals": {
                "token.actions.githubusercontent.com:aud": ["sts.amazonaws.com"],
                "token.actions.githubusercontent.com:sub": [
                    "repo:octo-org@123456/octo-repo@456789:ref:refs/heads/main",
                ],
            },
        },
    )],
    policies             = {
        "write-website": [
            Statement(actions = ["s3:ListBucket"], resources = ["arn:aws:s3:::example-website"]),
            Statement(
                actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"],
                resources = ["arn:aws:s3:::example-website/*"],
            ),
        ],
    },
)

# Nobody else can change the website, and nobody can use HTTP without TLS. An administrator who must change an object
# first changes this policy.
aws.s3_bucket_policy(
    bucket     = website,
    statements = [
        Statement(
            sid        = "OnlyDeployWrites",
            effect     = "Deny",
            principals = [Principal(aws = "*")],
            actions    = ["s3:PutObject", "s3:DeleteObject"],
            resources  = ["arn:aws:s3:::example-website/*"],
            conditions = {
                "ArnNotEquals": {
                    "aws:PrincipalArn": ["arn:aws:iam::222222222222:role/deploy/website"],
                },
            },
        ),
        Statement(
            sid        = "OnlyTls",
            effect     = "Deny",
            principals = [Principal(aws = "*")],
            actions    = ["s3:*"],
            resources  = ["arn:aws:s3:::example-website", "arn:aws:s3:::example-website/*"],
            conditions = {"Bool": {"aws:SecureTransport": ["false"]}},
        ),
    ],
)
