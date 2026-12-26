#!/usr/bin/env bash
# Checks that scripts/pinned-installs.sh still FAILS on the faults it exists to
# catch, still PASSES on what it must not catch, and REFUSES to report success
# when it measured nothing. The estate's house pattern: a regex gate does not
# break loudly, it stops matching and says OK.
#
# Every case works on a copy in a temp directory (the tree is never edited),
# asserts its mutation changed the copy (a mutation that applied nothing proves
# nothing), and the unmutated copy must pass first (a gate already red cannot
# be judged).
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
GATE="$PWD/scripts/pinned-installs.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
cases=0

fresh() {
  rm -rf "$work/c"; mkdir -p "$work/c/wf"
  cp Dockerfile requirements-zig.txt "$work/c/"
  cp .github/workflows/*.yml "$work/c/wf/"
}

run_gate() {
  DOCKERFILE="$work/c/Dockerfile" REQUIREMENTS_DIR="$work/c" WORKFLOWS_DIR="$work/c/wf" \
    "$GATE" > "$work/out" 2>&1
  echo $?
}

# mutate FILE OLD NEW: literal replace of every occurrence, must change something
mutate() {
  python3 - "$work/c/$1" "$2" "$3" <<'PY' || { echo "  mutation did not apply: $2"; return 1; }
import sys
path, old, new = sys.argv[1:4]
s = open(path, encoding="utf-8").read()
if old not in s:
    sys.exit(1)
open(path, "w", encoding="utf-8").write(s.replace(old, new))
PY
}

# expect NAME WANT_EXIT WANT_TEXT FILE OLD NEW
expect() {
  local name="$1" want="$2" text="$3" file="$4" old="$5" new="$6"
  cases=$((cases + 1))
  fresh
  if [ "$(run_gate)" != 0 ]; then
    echo "UNJUDGEABLE  $name: the gate fails on the unmutated tree"; cat "$work/out"
    failures=$((failures + 1)); return
  fi
  if [ "$file" = "-" ]; then
    rm -f "$work/c/$old"
  elif ! mutate "$file" "$old" "$new"; then
    echo "BROKEN CASE  $name"; failures=$((failures + 1)); return
  fi
  local got; got="$(run_gate)"
  if [ "$got" = "$want" ] && grep -qF -- "$text" "$work/out"; then
    echo "ok           $name (exit $got)"
  else
    echo "TOOTHLESS    $name: wanted exit $want with \"$text\", got exit $got:"
    sed 's/^/    /' "$work/out"
    failures=$((failures + 1))
  fi
}

# --- must FAIL (exit 1) ---------------------------------------------------------
# The base is read from the Dockerfile: a digest written here went stale on every
# base-image update, and the case then mutated nothing.
base="$(sed -n 's/^FROM \([^ ]*@sha256:[0-9a-f]*\).*/\1/p' Dockerfile | head -1)"
expect "FROM by tag" 1 "not pinned by digest" Dockerfile \
  "${base:-no FROM with a digest in the Dockerfile}" "${base%@*}"
expect "apt package without =version" 1 "apt package make has no =version" Dockerfile \
  "make=4.4.1-2" "make"
expect "apt without a snapshot source" 1 "no snapshot.debian.org" Dockerfile \
  "http://snapshot.debian.org/archive/" "http://deb.debian.org/"
expect "apt snapshot ARG not a timestamp" 1 "not YYYYMMDDTHHMMSSZ" Dockerfile \
  "ARG DEBIAN_SNAPSHOT=20261210T000000Z" "ARG DEBIAN_SNAPSHOT=latest"
expect "pip without --require-hashes" 1 "without --require-hashes" Dockerfile \
  "--require-hashes --no-deps" "--no-deps"
expect "requirement without a hash" 1 "has no --hash=sha256" requirements-zig.txt \
  "ziglang==0.17.1 \\" "ziglang==0.17.1 #"
expect "requirement without a version" 1 "is not name==version" requirements-zig.txt \
  "ziglang==0.17.1" "ziglang"
expect "cargo install without --version" 1 "lacks --version" Dockerfile \
  'cargo install --locked --version "${CARGO_AUDIT_VERSION}" cargo-audit' 'cargo install --locked cargo-audit'
expect "cargo install without --locked" 1 "lacks --locked" Dockerfile \
  'cargo install --locked --version "${CARGO_MUTANTS_VERSION}"' 'cargo install --version "${CARGO_MUTANTS_VERSION}"'
expect "cargo version ARG without a default" 1 "has no default" Dockerfile \
  "ARG CARGO_LLVM_COV_VERSION=0.9.4" "ARG CARGO_LLVM_COV_VERSION"
expect "cargo version ARG is a word" 1 "is not an exact X.Y.Z" Dockerfile \
  "ARG CARGO_ZIGBUILD_VERSION=0.24.1" "ARG CARGO_ZIGBUILD_VERSION=latest"
expect "Rust toolchain is a channel" 1 "is a channel" Dockerfile \
  "ARG RUST_VERSION=1.100.1" "ARG RUST_VERSION=stable"
expect "download without sha256sum -c" 1 "no \`sha256sum -c\`" Dockerfile \
  'sha256sum -c -' 'cat'
expect "an installer the gate cannot read" 1 "cannot read" Dockerfile \
  "WORKDIR /src" "RUN npm install -g something
WORKDIR /src"
expect "ADD of a URL" 1 "ADD of a URL" Dockerfile \
  "WORKDIR /src" "ADD https://example.com/tool.tar.gz /tmp/
WORKDIR /src"
expect "action pinned to a tag" 1 "not pinned to a commit SHA" wf/image.yml \
  "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1" "actions/checkout@v7"
expect "rolling runner label" 1 "rolling label" wf/image.yml \
  "runs-on: ubuntu-24.04" "runs-on: ubuntu-latest"

# --- must PASS (exit 0): things that look like installs and are not -----------
expect "apt package named curl is not a download" 0 "OK:" Dockerfile \
  "jq=1.7.1-6+deb13u4" "jq=1.7.1-6+deb13u4 wget=1.25.0-2"
expect "a commented-out unpinned install is not read" 0 "OK:" Dockerfile \
  "WORKDIR /src" "# RUN cargo install cargo-nextest
WORKDIR /src"
expect "cargo install --list is not an install" 0 "OK:" Dockerfile \
  "cargo install --list" "cargo install --list; cargo install --list"
expect "rustup target add is not a toolchain install" 0 "OK:" Dockerfile \
  "rustup target add" "rustup target add wasm32-unknown-unknown"

# --- must say MEASURED NOTHING (exit 2) ---------------------------------------
expect "no Dockerfile" 2 "measured nothing" - Dockerfile ""
expect "no FROM" 2 "measured nothing" Dockerfile \
  "FROM debian:trixie-slim@sha256:" "# FROM debian:trixie-slim@sha256:"
expect "no workflows" 2 "measured nothing" - wf/image.yml ""

echo
if [ "$failures" -ne 0 ]; then
  echo "$failures of $cases teeth cases failed."
  exit 1
fi
echo "OK: $cases teeth cases: the pin gate fails on every planted fault, passes the look-alikes, and refuses an empty read."
