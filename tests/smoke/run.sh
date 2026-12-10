#!/usr/bin/env bash
# Runs INSIDE the image. Builds the smoke crate for both musl targets with
# cargo zigbuild, requires each binary to be statically linked for the right
# machine, runs the one native to this runner, and builds the gnu host target
# with plain cargo. Any failure exits non-zero.
set -euo pipefail

cd "$(dirname "$0")"
echo "== versions"
rustc --version
cargo --version
zig version
cargo install --list
for tool in cargo-zigbuild cargo-auditable cargo-audit cargo-llvm-cov cargo-mutants; do
  command -v "$tool" >/dev/null || { echo "FAIL: $tool is not on PATH"; exit 1; }
done
protoc --version
# The eBPF build deps (tokenfuse radar): clang, the llvm tools, libelf headers.
clang --version | head -1
ls /usr/lib/llvm-*/bin/llvm-objcopy >/dev/null 2>&1 || { echo "FAIL: the llvm tools are missing (llvm)"; exit 1; }
[ -f /usr/include/libelf.h ] || { echo "FAIL: libelf.h is missing (libelf-dev)"; exit 1; }

export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-/tmp/smoke-target}"
native="$(uname -m)"
for target in x86_64-unknown-linux-musl aarch64-unknown-linux-musl; do
  echo "== cargo zigbuild --target $target"
  cargo zigbuild --locked --release --target "$target"
  bin="$CARGO_TARGET_DIR/$target/release/rust-builder-smoke"
  desc="$(file -b "$bin")"
  echo "   $desc"
  case "$desc" in
    *"statically linked"*|*"static-pie linked"*) ;;
    *) echo "FAIL: $target binary is not static"; exit 1 ;;
  esac
  case "$target" in
    x86_64-*)  want="x86-64" ;;
    aarch64-*) want="aarch64" ;;
  esac
  case "$desc" in
    *"$want"*) ;;
    *) echo "FAIL: $target binary is not for $want"; exit 1 ;;
  esac
  if [ "${target%%-*}" = "$native" ]; then
    out="$("$bin")"
    echo "   ran: $out"
    [ "$out" = "smoke: C says 42" ] || { echo "FAIL: unexpected output"; exit 1; }
  fi
done

echo "== cargo build (gnu host)"
cargo build --locked --release
"$CARGO_TARGET_DIR/release/rust-builder-smoke"
echo "smoke OK on $native"
