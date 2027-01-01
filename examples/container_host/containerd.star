# The files of containerd, and of the agent that tells it what to run.

CONTAINERD = {
    "/etc/containerd/config.toml":                        "container_host/containerd.toml",
    "/etc/systemd/system/agent.service":                  "container_host/agent.service",
    "/etc/systemd/system/containerd.service.d/srv.conf":  "container_host/containerd.conf",
    "/etc/systemd/system/multi-user.target.d/agent.conf": "container_host/multi-user.conf",
    "/usr/bin/agent":                                     "build/agent",
}
