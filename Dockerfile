# The estate's shared Rust builder: one image every Rust repository builds in,
# so the toolchain is raised in one place instead of in each workflow.
#
# Every input below is pinned, and scripts/pinned-installs.sh fails the build
# if one is not (CLAUDE.md, invariant 1):
#
#   base image    by digest
#   apt           a snapshot.debian.org timestamp AND pkg=version per package
#   Rust          rustup-init by version and sha256, the toolchain by exact
#                 version (rustup checks every component against the manifest)
#   zig           PyPI wheel by version and sha256 (--require-hashes)
#   cargo tools   cargo install --locked --version
#
# To raise a pin: change the ARG, open a pull request (the PR run builds both
# architectures and runs the smoke test), merge. The merge publishes.

FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

# --- apt, from the Debian archive as it stood at one moment -----------------
#
# clang, llvm and libelf-dev are for eBPF builds (tokenfuse's radar crate,
# aya-build and bpf-linker), so that job no longer installs them from a
# snapshot service on every run.
#
# The snapshot is plain http on purpose: the slim base has no CA bundle yet,
# and apt verifies every index against the Release signature regardless of
# transport. Valid-Until is not checked because a snapshot's Release files are
# expired by design. A snapshot outage delays a refresh of THIS image; it no
# longer blocks a release in any repository that builds in it.
ARG DEBIAN_SNAPSHOT=20261210T000000Z
RUN set -eux; \
    rm -f /etc/apt/sources.list.d/debian.sources /etc/apt/sources.list; \
    printf '%s\n' \
      'Types: deb' \
      "URIs: http://snapshot.debian.org/archive/debian/${DEBIAN_SNAPSHOT}" \
      'Suites: trixie trixie-updates' \
      'Components: main' \
      'Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg' \
      'Check-Valid-Until: no' \
      '' \
      'Types: deb' \
      "URIs: http://snapshot.debian.org/archive/debian-security/${DEBIAN_SNAPSHOT}" \
      'Suites: trixie-security' \
      'Components: main' \
      'Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg' \
      'Check-Valid-Until: no' \
      > /etc/apt/sources.list.d/snapshot.sources; \
    printf '%s\n' \
      'Acquire::Retries "8";' \
      'Acquire::http::Timeout "60";' \
      'APT::Install-Recommends "false";' \
      > /etc/apt/apt.conf.d/80-builder; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get -y upgrade; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y \
      ca-certificates=20250419+deb13u1 \
      curl=8.14.1-2+deb13u7 \
      git=1:2.47.3-0+deb13u1 \
      file=1:5.46-5 \
      gcc=4:14.2.0-1 \
      libc6-dev=2.41-12+deb13u6 \
      make=4.4.1-2 \
      pkg-config=1.8.1-4 \
      perl=5.40.1-6+deb13u1 \
      xz-utils=5.8.1-1+deb13u2 \
      jq=1.7.1-6+deb13u4 \
      python3=3.13.5-1 \
      python3-venv=3.13.5-1 \
      protobuf-compiler=3.21.12-11+deb13u1 \
      libprotobuf-dev=3.21.12-11+deb13u1 \
      clang=1:19.0-63 \
      llvm=1:19.0-63 \
      libelf-dev=0.192-4; \
    rm -rf /var/lib/apt/lists/*

# --- Rust ---------------------------------------------------------------------
ENV RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo \
    PATH=/usr/local/cargo/bin:$PATH
ARG RUSTUP_VERSION=1.29.3
ARG RUSTUP_SHA256_AMD64=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55
ARG RUSTUP_SHA256_ARM64=9f608c142e0e38a78957d0661ba1dfaf0b6fb37184cfaa4b9a0aa57af6184282
ARG RUST_VERSION=1.100.1
RUN set -eux; \
    case "$(dpkg --print-architecture)" in \
      amd64) triple=x86_64-unknown-linux-gnu;  sha="${RUSTUP_SHA256_AMD64}" ;; \
      arm64) triple=aarch64-unknown-linux-gnu; sha="${RUSTUP_SHA256_ARM64}" ;; \
      *) echo "unsupported architecture"; exit 1 ;; \
    esac; \
    curl --proto '=https' --tlsv1.2 -fsSL --retry 5 -o /tmp/rustup-init \
      "https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/${triple}/rustup-init"; \
    echo "${sha}  /tmp/rustup-init" | sha256sum -c -; \
    chmod +x /tmp/rustup-init; \
    /tmp/rustup-init -y --no-modify-path --profile minimal --default-toolchain "${RUST_VERSION}"; \
    rm /tmp/rustup-init; \
    rustup component add rustfmt clippy llvm-tools-preview; \
    rustup target add \
      x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu \
      x86_64-unknown-linux-musl aarch64-unknown-linux-musl; \
    rustup --version; cargo --version; rustc --version

# --- zig, the C toolchain for every musl target -------------------------------
#
# From PyPI, which serves the official Zig builds as wheels and which has no
# apt in the path. --require-hashes makes pip refuse anything not listed.
COPY requirements-zig.txt /tmp/requirements-zig.txt
RUN set -eux; \
    python3 -m venv /opt/ziglang; \
    /opt/ziglang/bin/pip install --no-cache-dir --disable-pip-version-check \
      --require-hashes --no-deps --only-binary :all: -r /tmp/requirements-zig.txt; \
    zigdir="$(/opt/ziglang/bin/python -c 'import os, ziglang; print(os.path.dirname(ziglang.__file__))')"; \
    ln -s "${zigdir}/zig" /usr/local/bin/zig; \
    rm /tmp/requirements-zig.txt; \
    zig version

# --- cargo tools ----------------------------------------------------------------
#
# What the Rust repositories' release, ci, coverage and mutation jobs install
# today, at the newest release on the day of the pin. Built here once a month
# rather than in every job.
ARG CARGO_ZIGBUILD_VERSION=0.24.1
ARG CARGO_AUDITABLE_VERSION=0.7.8
ARG CARGO_AUDIT_VERSION=0.23.0
ARG CARGO_LLVM_COV_VERSION=0.9.4
ARG CARGO_MUTANTS_VERSION=27.1.0
RUN set -eux; \
    export CARGO_TARGET_DIR=/tmp/cargo-target; \
    cargo install --locked --version "${CARGO_ZIGBUILD_VERSION}" cargo-zigbuild; \
    cargo install --locked --version "${CARGO_AUDITABLE_VERSION}" cargo-auditable; \
    cargo install --locked --version "${CARGO_AUDIT_VERSION}" cargo-audit; \
    cargo install --locked --version "${CARGO_LLVM_COV_VERSION}" cargo-llvm-cov; \
    cargo install --locked --version "${CARGO_MUTANTS_VERSION}" cargo-mutants; \
    rm -rf /tmp/cargo-target "${CARGO_HOME}/registry" "${CARGO_HOME}/git"; \
    chmod -R a+rwX "${CARGO_HOME}" "${RUSTUP_HOME}"; \
    cargo install --list

LABEL org.opencontainers.image.source="https://github.com/TAIPANBOX/rust-builder" \
      org.opencontainers.image.description="Shared Rust builder: Rust ${RUST_VERSION}, zig, cargo-zigbuild, musl and gnu targets for amd64 and arm64" \
      org.opencontainers.image.licenses="Apache-2.0" \
      dev.taipanbox.rust-version="${RUST_VERSION}"

WORKDIR /src
