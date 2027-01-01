# Sandboxes for the code that agents write, in a cluster of their own.

project(name = "coreweave-sandbox")

zone = "US-EAST-04A"

vpc = coreweave.networking_vpc(
    name                    = "sandboxes",
    zone                    = zone,
    disable_public_services = True,
    disable_public_access   = False,
    vpc_prefixes            = [
        VpcPrefix(name = "pods", value = "10.0.0.0/13", type = "POD"),
        VpcPrefix(name = "services", value = "10.16.0.0/22", type = "SERVICE"),
        VpcPrefix(name = "load-balancers", value = "10.32.4.0/22", type = "LOAD_BALANCER"),
    ],
)

# Only the office can reach the Kubernetes API server.
cluster = coreweave.cks_cluster(
    name                   = "sandboxes",
    zone                   = zone,
    vpc                    = vpc,
    version                = "v1.38",
    pod_cidr_name          = "pods",
    service_cidr_name      = "services",
    internal_lb_cidr_names = ["load-balancers"],
    kube_api_access        = KubeApiAccess(
        public = KubeApiPublicAccess(allow_cidrs = ["203.0.113.0/24"]),
    ),
    kubelet                = '{"maxPods": 200}',
)

# A sandbox can reach only one package index. It gets no GPU, and it ends after an hour.
coreweave.sandbox_managed_runner(
    runner_id    = "agents",
    cluster      = cluster,
    display_name = "Code of agents",
    spec         = SandboxRunnerSpec(
        release_channel    = "RELEASE_CHANNEL_STABLE",
        maintenance_policy = SandboxMaintenancePolicy(
            windows = [SandboxMaintenanceWindow(cron = "0 2 * * SAT", duration_seconds = 3600)],
        ),
        data_plane         = SandboxDataPlane(disabled = True),
        overrides          = SandboxOverrides(scaling = SandboxScaling(replicas = 2)),
    ),
    policy       = SandboxPolicy(
        control_plane_access = SandboxControlPlaneAccess(
            source_ip_allowlist = SandboxSourceIpAllowlist(cidrs = ["203.0.113.0/24"]),
        ),
        constraints          = SandboxConstraints(
            resources = SandboxResourceConstraints(
                default_cpu    = "1",
                default_memory = "2Gi",
                max_cpu        = "8",
                max_memory     = "32Gi",
                max_gpu_count  = 0,
            ),
            network   = SandboxNetworkConstraints(
                allowed_egress  = [SandboxEgressRule(https_hostname = "packages.example.com")],
                allowed_ingress = [SandboxIngressRule(tenant = "TENANT_SCOPE_SAME_USER")],
            ),
            security  = SandboxSecurityConstraints(allow_privileged = False),
            lifecycle = SandboxLifecycleConstraints(default_lifetime_seconds = 3600),
            volumes   = SandboxVolumeConstraints(max_size = "100Gi"),
        ),
    ),
)
