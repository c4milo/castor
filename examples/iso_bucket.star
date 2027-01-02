# The servers of a rack install themselves from an ISO image. Their BMCs download it from a bucket, over http and without a
# login, because most BMCs have no credentials of AWS.

project(name = "iso-bucket")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

# The address that the network of the BMCs has on the internet.
DATA_CENTER = "203.0.113.10/32"

system = oci_image(
    name         = "web",
    files        = {"/usr/bin/server": "build/server-amd64"},
    architecture = "amd64",
    entrypoint   = ["/usr/bin/server"],
)
iso = iso_image(
    name        = "web",
    images      = [system],
    kernels     = {"amd64": "build/vmlinuz-amd64"},
    cmdline     = "console=ttyS0 panic=10",
    certificate = "secure_boot.pem",
    install_on  = "smallest_disk",
)

images = aws.s3_bucket(
    name                  = "example-iso-images",
    region                = virginia,
    # S3 needs the name of a page, but this bucket has none.
    website_configuration = WebsiteConfiguration(index_document = "index.html"),
)
# Only the data center can download the images. S3 does not call this policy public, so the bucket keeps its block of public
# access.
aws.s3_bucket_policy(
    bucket     = images,
    statements = [Statement(
        principals = [Principal(aws = "*")],
        actions    = ["s3:GetObject"],
        resources  = ["arn:aws:s3:::example-iso-images/iso/*"],
        conditions = {"IpAddress": {"aws:SourceIp": [DATA_CENTER]}},
    )],
)
aws.s3_object(bucket = images, iso_image = iso, prefix = "iso/")
