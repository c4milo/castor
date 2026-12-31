# A network with one public and one private subnet in each of three zones.

def network(name: str, region: Region, region_name: str, prefix: str) -> struct:
    vpc = aws_vpc(name = name, region = region, cidr_block = prefix + ".0.0/16")
    gateway = aws_internet_gateway(name = name, region = region)
    aws_vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)

    public_routes = aws_route_table(name = name + "-public", vpc = vpc)
    aws_route(
        route_table            = public_routes,
        destination_cidr_block = "0.0.0.0/0",
        internet_gateway       = gateway,
    )

    private_routes = aws_route_table(name = name + "-private", vpc = vpc)
    aws_vpc_endpoint(
        name         = name + "-s3",
        vpc          = vpc,
        service_name = "com.amazonaws.%s.s3" % region_name,
        route_tables = [public_routes, private_routes],
    )

    zones = [region_name + letter for letter in ["a", "b", "c"]]

    def make_subnets(kind: str, first: int, route_table: RouteTable) -> list[Subnet]:
        made: list[Subnet] = []
        for index, zone in enumerate(zones):
            subnet = aws_subnet(
                name              = "%s-%s-%d" % (name, kind, index + 1),
                vpc               = vpc,
                cidr_block        = "%s.%d.0/24" % (prefix, first + index),
                availability_zone = zone,
            )
            aws_subnet_route_table_association(subnet = subnet, route_table = route_table)
            made.append(subnet)
        return made

    public = make_subnets("public", 0, public_routes)
    private = make_subnets("private", 100, private_routes)

    # The way out for the private subnets. All three zones share one gateway, which costs less than one for each.
    address = aws_eip(name = name + "-nat", region = region)
    nat = aws_nat_gateway(name = name, subnet = public[0], eip = address)
    aws_route(route_table = private_routes, destination_cidr_block = "0.0.0.0/0", nat_gateway = nat)

    return struct(vpc = vpc, zones = zones, public = public, private = private)
