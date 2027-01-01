# A web server as a container image, in a repository of Amazon ECR in each of two regions.

project(name = "container-registry")

production = aws.account(name = "production", id = "222222222222")

server = oci_image(
    name         = "web",
    files        = {"/usr/bin/server": "build/server-arm64"},
    architecture = "arm64",
    entrypoint   = ["/usr/bin/server"],
)

def add_to_registry(region: Region) -> None:
    """Declares the repository of one region, and the image in it."""
    repository = aws.ecr_repository(name = "shop/web", region = region, tags = {"team": "web"})
    aws.ecr_image(repository = repository, oci_image = server)

add_to_registry(aws.region(account = production, name = "us-east-1"))
add_to_registry(aws.region(account = production, name = "eu-west-1"))
