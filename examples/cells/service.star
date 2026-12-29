# A service that keeps data or state: a fixed number of machines, each with a name and a volume of its own.

load("cells/access.star", "access")

def service(
        name: str,
        account: AwsAccount,
        region: AwsRegion,
        vpc: Vpc,
        subnets: list[Subnet],
        zones: list[str],
        image_id: str,
        instance_type: str,
        count: int,
        volume_size: int,
        ingress: list[Ingress],
        policies: list[IamManagedPolicy]) -> SecurityGroup:
    machines = access(name, account, vpc, ingress, policies)
    for index in range(count):
        zone = index % len(subnets)
        machine = aws_instance(
            name = "%s-%d" % (name, index + 1),
            subnet = subnets[zone],
            image_id = image_id,
            instance_type = instance_type,
            security_groups = [machines.group],
            iam_instance_profile = machines.profile,
        )
        volume = aws_volume(
            name = "%s-%d" % (name, index + 1),
            region = region,
            availability_zone = zones[zone],
            size = volume_size,
        )
        aws_volume_attachment(volume = volume, instance = machine, device = "/dev/sdf")
    return machines.group
