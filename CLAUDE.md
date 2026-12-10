# rust-builder

The shared Rust build image of the TAIPANBOX estate
(`ghcr.io/taipanbox/rust-builder`). Rust repositories build inside it so the
toolchain is raised in one place.

`@decided 2026-12-10`: musl release legs link with cargo-zigbuild and zig from
PyPI instead of apt's musl-tools, and every Rust repository builds in one shared
builder image on ghcr, so the toolchain is updated in one place. Moving
tokenfuse, trailryx, taipan and genaryx onto the image is a later step.

## Invariants

1. **Nothing goes into the image without a pin.** Base image by digest; apt
   from a snapshot.debian.org timestamp with `pkg=version` on every package;
   rustup-init by sha256 and the toolchain by exact version; zig by wheel
   sha256 with `--require-hashes`; every `cargo install` with `--locked` and
   `--version`; every action by commit SHA; no `-latest` runner. An installer
   the gate cannot read fails it. *(gate: `scripts/pinned-installs.sh`, teeth
   in `scripts/gates-have-teeth.sh`, both run in `image.yml` job `pins` before
   any build)*
2. **A pull request runs the same build as main, and only publishing is
   guarded off it.** *(gate: estate-gates C17; `image.yml` builds and smoke
   tests on `pull_request`, push/sign/attest steps carry
   `if: github.event_name != 'pull_request'`)*
3. **Every published image works for its purpose before it is tagged.** The
   smoke test runs inside the pushed per-arch digest, and the manifest list is
   created only after both pass. *(gate: `image.yml`, `needs: build`)*
4. **Image signatures use the legacy bundle flags.** *(gate: estate-gates C26)*
5. **PR runs cancel their superseded run; main and the schedule never do.**
   *(gate: estate-gates C30)*

## Working here

- No cargo on the Mac: the image and the smoke test build only in Actions.
- `./scripts/pinned-installs.sh` and `./scripts/gates-have-teeth.sh` need only
  python3 and run anywhere.
- Raising Rust: `ARG RUST_VERSION` from
  https://static.rust-lang.org/dist/channel-rust-stable.toml. Raising rustup:
  `ARG RUSTUP_VERSION` and both `RUSTUP_SHA256_*` from
  `https://static.rust-lang.org/rustup/archive/<v>/<triple>/rustup-init.sha256`.
- Raising apt: move `ARG DEBIAN_SNAPSHOT` and re-read every package version
  from that snapshot's Packages files (main, trixie-updates, trixie-security).
