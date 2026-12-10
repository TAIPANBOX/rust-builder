# rust-builder

The shared build image for the TAIPANBOX Rust repositories. One image holds the
whole Rust toolchain, so raising Rust, zig or a cargo tool is one reviewed pull
request here instead of an edit in every repository's workflows.

`ghcr.io/taipanbox/rust-builder:<tag>`, for `linux/amd64` and `linux/arm64`, built
natively on each.

## What is in it

| | version | how it is pinned |
|---|---|---|
| base | Debian 13 (trixie) slim | image digest |
| system packages | gcc, libc6-dev, git, curl, file, make, pkg-config, perl, jq, python3, protobuf-compiler, clang, llvm, libelf-dev | snapshot.debian.org timestamp and `pkg=version` |
| Rust | 1.100.1, with rustfmt, clippy, llvm-tools-preview | rustup-init by sha256, toolchain by exact version |
| targets | `x86_64`/`aarch64` `-unknown-linux-musl` and `-unknown-linux-gnu` | the toolchain |
| zig | 0.17.1, from PyPI | wheel sha256 (`--require-hashes`) |
| cargo-zigbuild | 0.24.1 | `cargo install --locked --version` |
| cargo-auditable | 0.7.8 | same |
| cargo-audit | 0.23.0 | same |
| cargo-llvm-cov | 0.9.4 | same |
| cargo-mutants | 27.1.0 | same |

The exact values live in the [Dockerfile](Dockerfile) and
[requirements-zig.txt](requirements-zig.txt); the table is a summary.
`scripts/pinned-installs.sh` fails the build if any input is unpinned.

SBOMs of the estate's release artifacts come from syft (`anchore/sbom-action`)
on the runner, so no SBOM generator is baked in here.

## Tags

- `:<rust-version>-<yyyymmdd>`, for example `:1.100.1-20261210`: one publish.
- `:stable`: the newest publish. It moves.

Publishes happen on every merge to `main` and on the 1st of each month, and
only from `main`. Pin the digest; the tag in front of it is for the reader.

## Using it in a workflow

```yaml
jobs:
  build:
    runs-on: ubuntu-24.04          # ubuntu-24.04-arm for the arm64 image
    container: ghcr.io/taipanbox/rust-builder:<tag>@sha256:<digest>
    steps:
      - uses: actions/checkout@<sha>
      - run: cargo zigbuild --locked --release --target x86_64-unknown-linux-musl
```

A static musl binary for either architecture builds on either runner:
`cargo zigbuild` uses zig as the C compiler and linker, so crates with C in
them (`ring`, `zstd-sys`) link without `musl-tools`.

## Verifying it

The manifest list and each per-architecture image are signed keyless by this
repository's `image.yml` on `main`, in the legacy signature format that
policy-controller reads (hence `--new-bundle-format=false` on cosign 3):

```sh
cosign verify --new-bundle-format=false ghcr.io/taipanbox/rust-builder:<tag>@sha256:<digest> \
  --certificate-identity-regexp '^https://github.com/TAIPANBOX/rust-builder/\.github/workflows/image\.yml@refs/heads/main$' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

Build provenance (manifest list) and the SPDX SBOM (each architecture):

```sh
gh attestation verify oci://ghcr.io/taipanbox/rust-builder:<tag>@sha256:<digest> -R TAIPANBOX/rust-builder
gh attestation verify oci://ghcr.io/taipanbox/rust-builder:<tag>@sha256:<per-arch-digest> -R TAIPANBOX/rust-builder \
  --predicate-type https://spdx.dev/Document/v2.3
```

## Raising a pin

Edit the `ARG` in the Dockerfile (or the version and both hashes in
`requirements-zig.txt`) and open a pull request. The PR builds both
architectures and runs `tests/smoke/run.sh` inside each: a crate with one C
dependency built with `cargo zigbuild` for both musl targets, required to be
static and for the right machine, and run where it is native. Merging
publishes.

## License

Apache-2.0
