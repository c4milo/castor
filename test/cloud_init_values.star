# Values that a parser of YAML can change. tools/cloud_init/check_user_data.py compares them with cloud_init_values.json.

project(name = "values")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")
vpc = aws.vpc(name = "values", region = virginia, cidr_block = "10.0.0.0/16")
group = aws.security_group(
    name        = "values",
    vpc         = vpc,
    description = "Values",
    ingress     = [],
    egress      = [],
)

aws.launch_template(
    name            = "values",
    region          = virginia,
    image_id        = "ami-0123456789abcdef0",
    instance_type   = "m7a.large",
    security_groups = [group],
    user_data       = cloud_config(
        package_update = True,
        runcmd         = [
            "echo '😀' \"é\" \\ \t # : {}",
            ["printf", "a\nb\r\n", "\x00\x07\x1b\x7f\u0085\u00a0\u2028\u2029\ufffe\uffff"],
            None,
            [
                "yes",
                "no",
                "null",
                "~",
                "1",
                "1.0",
                "1e3",
                "0644",
                "0x1f",
                "12:30",
                "2027-01-31",
                "",
                " a ",
                "- b",
            ],
        ],
        write_files    = [
            cloud_init.WriteFile(
                path        = "/etc/mail",
                content     = "MIME-Version: 1.0\n\ttab\n",
                permissions = "0644",
                defer       = False,
            ),
        ],
        salt_minion    = cloud_init.SaltMinion(
            conf = {
                "😀 \"key\"": [1, -1, 1.0, 0.5, 1e20, 1e-7, 9223372036854775807],
                "yes":       {"1": True, "no": False, "null": None, "empty": [], "none": {}},
            },
        ),
    ),
)
