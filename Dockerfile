# Build environment for backporting Debian sid's OpenSSH packaging to trixie.
#
# Deliberately lean: everything that comes from debian/control is installed at
# runtime by mk-build-deps, so this image only carries the tooling.
FROM debian:trixie

ENV DEBIAN_FRONTEND=noninteractive
ENV LC_ALL=C.UTF-8

RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        devscripts \
        dpkg-dev \
        equivs \
        fakeroot \
        git \
        jq \
        libdistro-info-perl \
        xz-utils \
    && rm -rf /var/lib/apt/lists/*

# dpkg-buildpackage refuses to run as an unprivileged user in a container
# without fakeroot, and mk-build-deps needs to call apt. Running as root is the
# simplest reliable option inside an ephemeral container.
WORKDIR /work
