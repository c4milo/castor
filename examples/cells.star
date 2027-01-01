# The same services in two regions. Each copy is a cell.

load("cells/cell.star", "cell")

project(name = "cells")

production = aws.account(name = "production", id = "222222222222")

cell(
    "us-east",
    production,
    "us-east-1",
    prefix   = "10.16",
    image_id = "ami-0123456789abcdef0",
    domain   = "us-east.example.com",
)
cell(
    "eu-west",
    production,
    "eu-west-1",
    prefix   = "10.17",
    image_id = "ami-0fedcba9876543210",
    domain   = "eu-west.example.com",
)
