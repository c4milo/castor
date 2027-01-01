# A PostgreSQL database in private subnets, and a secret that holds the application's key for a payment provider.

project(name = "database")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")
vpc = aws.vpc(name = "shop", region = virginia, cidr_block = "10.0.0.0/16")

# RDS needs subnets in two availability zones, also for a database in one of them.
private = [
    aws.subnet(
        name              = "database-" + zone,
        vpc               = vpc,
        cidr_block        = block,
        availability_zone = "us-east-1" + zone,
    )
    for zone, block in [("a", "10.0.10.0/24"), ("b", "10.0.11.0/24")]
]
subnets = aws.db_subnet_group(
    name        = "shop",
    description = "The private subnets of the shop",
    subnets     = private,
)

# Only the application can open connections to the database.
application = aws.security_group(
    name        = "application",
    vpc         = vpc,
    description = "The servers of the application",
    ingress     = [],
    egress      = [Egress(cidr_ip = "0.0.0.0/0")],
)
database = aws.security_group(
    name        = "database",
    vpc         = vpc,
    description = "Lets the application open connections",
    ingress     = [Ingress(from_port = 5432, to_port = 5432, source_security_group = application)],
    egress      = [],
)

parameters = aws.db_parameter_group(
    name        = "shop-postgres16",
    region      = virginia,
    family      = "postgres16",
    description = "Refuses connections without TLS, and logs slow queries",
    parameters  = {
        "rds.force_ssl":              "1",
        "log_min_duration_statement": "500",
    },
)

# RDS makes the password of the master user, and keeps it in Secrets Manager.
aws.db_instance(
    name                           = "shop",
    engine                         = "postgres",
    engine_version                 = "16.9",
    db_instance_class              = "db.m7g.large",
    allocated_storage              = 100,
    max_allocated_storage          = 500,
    db_subnet_group                = subnets,
    vpc_security_groups            = [database],
    db_parameter_group             = parameters,
    master_username                = "shop_owner",
    db_name                        = "shop",
    multi_az                       = True,
    backup_retention_period        = 14,
    preferred_backup_window        = "03:00-04:00",
    preferred_maintenance_window   = "sun:05:00-sun:06:00",
    copy_tags_to_snapshot          = True,
    deletion_protection            = True,
    enable_cloudwatch_logs_exports = ["postgresql", "upgrade"],
    tags                           = {"team": "shop"},
)

# The encrypted value is only an example, and your key cannot decrypt it. For a secret of your own, delete
# database_secrets.json, and run this in its folder:
# castor secrets set database_secrets.json payment_provider api_key
aws.secrets_manager_secret(
    name          = "shop/payment-key",
    region        = virginia,
    description   = "The key for the API of the payment provider",
    secret_string = encrypted_secret(
        file  = "database_secrets.json",
        names = ["payment_provider", "api_key"],
    ),
)
