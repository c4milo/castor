# Two servers that only run containers. Each has a small system, which changes rarely: systemd, chronyd and containerd. The
# agent, a program of your own, starts the containers. Their data is on other disks than the system.
# docs/container_host.md says how to make build/root.tar, and what each file does.

load("container_host/containerd.star", "CONTAINERD")
load("container_host/host.star", "container_host")

# A failed disk loses all data of this server.
container_host(
    "cache",
    architecture = "amd64",
    raid_level   = "raid0",
    data_disks   = 3,
    runtime      = CONTAINERD,
)
# This server keeps its data when one of the two disks fails.
container_host(
    "database",
    architecture = "amd64",
    raid_level   = "raid1",
    data_disks   = 2,
    runtime      = CONTAINERD,
)
