load("network.star", "main")

main(
    environment = "staging",
    account_id  = "333333333333",
    region      = "us-east-1",
    cidr_block  = "10.1.0.0/16",
    zones       = ["a"],
)
