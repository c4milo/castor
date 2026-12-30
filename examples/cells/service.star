# A service that keeps data or state: a fixed number of instances, each with a name and a volume of its own.

load("cells/access.star", "access")

def service(
    name: str,
    account: Account,
    region: Region,
    vpc: Vpc,
    subnets: list[Subnet],
    zones: list[str],
    image_id: str,
    instance_type: str,
    count: int,
    volume_size: int,
    ingress: list[Ingress],
    policies: list[IamManagedPolicy],
) -> SecurityGroup:
    shared = access(name, account, vpc, ingress, policies)
    for index in range(count):
        zone = index % len(subnets)
        instance = aws_instance(
            name                 = "%s-%d" % (name, index + 1),
            subnet               = subnets[zone],
            image_id             = image_id,
            instance_type        = instance_type,
            security_groups      = [shared.group],
            iam_instance_profile = shared.profile,
        )
        volume = aws_volume(
            name              = "%s-%d" % (name, index + 1),
            region            = region,
            availability_zone = zones[zone],
            size              = volume_size,
        )
        aws_volume_attachment(volume = volume, instance = instance, device = "/dev/sdf")
    return shared.group
