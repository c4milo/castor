# Compiles a Linux kernel. castor gives the build arguments, and it writes the files that COPY names.

# The official image debian:trixie-slim, for amd64 and for arm64.
FROM docker.io/library/debian@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 AS debian

FROM debian AS source
# The packages come from the state of Debian at one time, so each build has the same compiler. Clang makes the same kernel on
# amd64 and on arm64. Debian has another build of GCC for each of them.
RUN archive=http://snapshot.debian.org/archive time=20261230T000000Z \
    && rm -f /etc/apt/sources.list.d/* \
    && printf 'deb [check-valid-until=no] %s main\n' \
        "$archive/debian/$time trixie" \
        "$archive/debian/$time trixie-updates" \
        "$archive/debian-security/$time trixie-security" > /etc/apt/sources.list \
    && apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install --yes --no-install-recommends \
        bc bison ca-certificates clang curl dwarves flex libc6-dev libelf-dev libssl-dev lld llvm make perl python3 xz-utils zstd
# Such as 7.3.11.
ARG LINUX_VERSION
# The SHA-256 of linux-<version>.tar.xz.
ARG LINUX_SHA256
# Docker prints the whole step that fails, so each step has only one message.
RUN if ! curl -fsSL --retry 3 -o /linux.tar.xz "https://cdn.kernel.org/pub/linux/kernel/v${LINUX_VERSION%%.*}.x/linux-$LINUX_VERSION.tar.xz"; then \
        echo "castor: cannot download Linux $LINUX_VERSION from cdn.kernel.org. Check that this version exists, and that a container can use the internet"; \
        exit 1; \
    fi
RUN if ! echo "$LINUX_SHA256  /linux.tar.xz" | sha256sum -c; then \
        echo "castor: linux-$LINUX_VERSION.tar.xz does not have the sha256 of the file. Copy it from https://cdn.kernel.org/pub/linux/kernel/v${LINUX_VERSION%%.*}.x/sha256sums.asc"; \
        exit 1; \
    fi; \
    mkdir /linux && tar -xJf /linux.tar.xz -C /linux --strip-components=1 && rm /linux.tar.xz

FROM source AS build
# Without the KBUILD values, the kernel has the time and the name of the computer that compiled it.
ENV LLVM=1 LC_ALL=C KBUILD_BUILD_TIMESTAMP='1970-01-01 00:00:00 UTC' KBUILD_BUILD_USER=castor KBUILD_BUILD_HOST=castor KBUILD_BUILD_VERSION=1
COPY check_options.sh kernel.config required.config /castor/
WORKDIR /linux
# The name of the architecture in Linux: x86_64 or arm64.
ARG LINUX_ARCHITECTURE
# The path of the kernel in the source: arch/x86/boot/bzImage or arch/arm64/boot/Image.
ARG LINUX_IMAGE
RUN make ARCH="$LINUX_ARCHITECTURE" KCONFIG_ALLCONFIG=/castor/kernel.config alldefconfig && sh /castor/check_options.sh
# The files between the source and the kernel need more than 1 GiB, and the container program would keep them.
RUN make ARCH="$LINUX_ARCHITECTURE" -j"$(nproc)" "${LINUX_IMAGE##*/}" \
    && cp "$LINUX_IMAGE" /kernel \
    && make ARCH="$LINUX_ARCHITECTURE" clean

# The container of this image gives the kernel to castor.
FROM debian
COPY --from=build /kernel /notes /
CMD cat /notes >&2 && cat /kernel
