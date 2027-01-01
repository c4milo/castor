# The root file system of the host. docs/container_host.md has the command that makes the tar file.
FROM debian:13-slim AS system
# The packages that run the containers. Another runtime needs others, or none.
ARG RUNTIME_PACKAGES="containerd runc"
RUN apt-get update && apt-get install --yes --no-install-recommends \
    ca-certificates chrony dbus mdadm systemd systemd-resolved udev xfsprogs $RUNTIME_PACKAGES
RUN systemctl enable systemd-networkd
# host.sources has the NTP servers.
RUN sed -i '/^pool /d' /etc/chrony/chrony.conf
# The ID of the machine comes from its firmware, because of systemd.machine_id in host.star.
RUN rm -rf /var/lib/apt/lists/* /var/cache/apt/* /var/log/* /usr/share/doc /usr/share/man && : > /etc/machine-id

FROM scratch
COPY --from=system / /
