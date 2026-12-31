load("network.star", "main")

main(
    environment = "production",
    account_id  = "222222222222",
    region      = "us-east-1",
    cidr_block  = "10.0.0.0/16",
    zones       = ["a", "b", "c"],
)
