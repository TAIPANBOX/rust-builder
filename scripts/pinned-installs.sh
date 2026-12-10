#!/usr/bin/env bash
# Invariant 1 (CLAUDE.md): nothing goes into the image without a pin.
#
# An unpinned install is a dependency with no lockfile: the image built today
# and the image built next month from the same commit differ, and the repo that
# builds in it inherits a change nobody reviewed. This image exists so the
# whole Rust toolchain of the estate moves in one reviewed pull request, which
# only holds if every input is named exactly.
#
# WHAT IS CHECKED, in the Dockerfile (comments and blank lines stripped,
# backslash continuations joined into one instruction):
#
#   FROM             @sha256:<64 hex>
#   ADD <url>        refused: a download with no checksum step
#   curl / wget      the same RUN instruction runs `sha256sum -c`
#   apt-get install  a snapshot.debian.org/archive/.../<YYYYMMDDTHHMMSSZ> source
#                    written in the Dockerfile, AND pkg=version on every package
#   pip install      --require-hashes and -r <file>; in that file every
#                    requirement is name==version with at least one sha256
#   cargo install    --locked AND --version <X.Y.Z> (`cargo install --list` only
#                    reads, and is not an install)
#   rustup           the default toolchain is an exact X.Y.Z, never a channel
#   ARG              an install that names ${VAR} needs `ARG VAR=<concrete>`
#
# and in .github/workflows: every `uses:` is pinned to a 40-hex commit and no
# `runs-on` is a rolling `-latest` label.
#
# A RUN that installs through a tool this script does not know (npm, go
# install, gem, a piped `| sh`) fails: an installer the gate cannot read is an
# installer the gate cannot vouch for.
#
# MEASURED NOTHING IS NOT A PASS: no Dockerfile, no FROM, or no install found
# at all ends the run as a failure that says so (exit 2).
#
# Paths can be overridden for the teeth cases:
#   DOCKERFILE=... REQUIREMENTS_DIR=... WORKFLOWS_DIR=... scripts/pinned-installs.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

python3 - <<'PY'
import glob
import os
import re
import sys

dockerfile = os.environ.get("DOCKERFILE", "Dockerfile")
req_dir = os.environ.get("REQUIREMENTS_DIR", os.path.dirname(dockerfile) or ".")
wf_dir = os.environ.get("WORKFLOWS_DIR", ".github/workflows")

problems = []


def fail(msg):
    problems.append(msg)
    print(f"FAIL: {msg}")


def measured_nothing(what):
    print("FAIL: this check measured nothing, so no claim about pinning is verified.")
    print(f"      {what}")
    sys.exit(2)


if not os.path.isfile(dockerfile):
    measured_nothing(f"{dockerfile} does not exist")

# --- read the Dockerfile into instructions ---------------------------------
instructions = []  # (first line number, text)
buf, start = "", None
with open(dockerfile, encoding="utf-8") as fh:
    for n, raw in enumerate(fh, 1):
        line = raw.rstrip("\n")
        if not buf and (not line.strip() or line.lstrip().startswith("#")):
            continue
        if buf and line.lstrip().startswith("#"):
            continue  # a comment line inside a continued instruction
        if start is None:
            start = n
        if line.endswith("\\"):
            buf += line[:-1] + " "
            continue
        buf += line
        instructions.append((start, buf.strip()))
        buf, start = "", None
if buf:
    instructions.append((start, buf.strip()))

args = {}
for _, ins in instructions:
    m = re.match(r"ARG\s+(\w+)(?:=(\S*))?\s*$", ins)
    if m:
        args[m.group(1)] = m.group(2) or ""

CONCRETE = re.compile(r"^v?\d+(\.\d+)+([-+][\w.+-]+)?$")


def resolve(token, where):
    """A literal, or ${VAR}/$VAR whose ARG default is concrete."""
    token = token.strip("\"'")
    m = re.fullmatch(r"\$\{?(\w+)\}?", token)
    if not m:
        return token
    name = m.group(1)
    if name not in args:
        fail(f"{where}: ${name} has no ARG in the Dockerfile")
        return None
    if not args[name]:
        fail(f"{where}: ARG {name} has no default, so the version is whatever the caller passes")
        return None
    return args[name]


froms = 0
installs = 0
snapshot_source = re.search(
    r"snapshot\.debian\.org/archive/[\w-]+/(\$\{?DEBIAN_SNAPSHOT\}?|\d{8}T\d{6}Z)",
    open(dockerfile, encoding="utf-8").read(),
)
if snapshot_source and snapshot_source.group(1).startswith("$"):
    snap = args.get("DEBIAN_SNAPSHOT", "")
    if not re.fullmatch(r"\d{8}T\d{6}Z", snap):
        fail("the apt snapshot source names ${DEBIAN_SNAPSHOT}, whose ARG default is not YYYYMMDDTHHMMSSZ")
        snapshot_source = None

for n, ins in instructions:
    where = f"{dockerfile}:{n}"
    kw = ins.split(None, 1)[0].upper()
    rest = ins[len(kw):].strip()

    if kw == "FROM":
        froms += 1
        image = rest.split()[0]
        if not re.search(r"@sha256:[0-9a-f]{64}$", image):
            fail(f"{where}: FROM {image} is not pinned by digest (@sha256:...)")
        continue
    if kw == "ADD" and re.search(r"https?://", rest):
        fail(f"{where}: ADD of a URL has no checksum step; use curl + sha256sum -c")
        continue
    if kw != "RUN":
        continue

    # split one RUN into its shell commands
    for cmd in re.split(r"&&|;|\|\|", rest):
        cmd = cmd.strip()
        words = cmd.split()
        if not words:
            continue

        if re.search(r"(?:^|\s)(curl|wget)\s", cmd) and "apt-get" not in cmd:
            installs += 1
            if "sha256sum -c" not in rest:
                fail(f"{where}: a download with no `sha256sum -c` in the same RUN")
            if re.search(r"\|\s*(ba|z)?sh\b", rest):
                fail(f"{where}: a download piped into a shell")

        if re.search(r"\bapt-get\b.*\binstall\b", cmd):
            installs += 1
            if not snapshot_source:
                fail(f"{where}: apt-get install with no snapshot.debian.org/archive/<timestamp> source in the Dockerfile")
            pkgs = [w for w in words[words.index("install") + 1:] if not w.startswith("-")]
            if not pkgs:
                fail(f"{where}: apt-get install names no package")
            for p in pkgs:
                if not re.fullmatch(r"[\w.+-]+=[\w.:+~-]+", p):
                    fail(f"{where}: apt package {p} has no =version")

        if re.search(r"\bpip3?\b.*\binstall\b", cmd):
            installs += 1
            if "--require-hashes" not in cmd:
                fail(f"{where}: pip install without --require-hashes")
            m = re.search(r"(?:^|\s)-r\s+(\S+)", cmd)
            if not m:
                fail(f"{where}: pip install without -r <requirements file>")
            else:
                reqs = os.path.join(req_dir, os.path.basename(m.group(1)))
                if not os.path.isfile(reqs):
                    fail(f"{where}: requirements file {reqs} not found beside the Dockerfile")
                else:
                    text = re.sub(r"\\\n", " ", open(reqs, encoding="utf-8").read())
                    entries = [l.split("#", 1)[0].strip() for l in text.splitlines()]
                    entries = [e for e in entries if e]
                    if not entries:
                        fail(f"{reqs}: no requirement in it, so pip installs nothing it can check")
                    for e in entries:
                        if not re.match(r"[\w.-]+==[\w.+!-]+\s", e + " "):
                            fail(f"{reqs}: `{e.split()[0]}` is not name==version")
                        if not re.search(r"--hash=sha256:[0-9a-f]{64}", e):
                            fail(f"{reqs}: `{e.split()[0]}` has no --hash=sha256")

        if re.match(r"cargo\s+install\b", cmd) and "--list" not in words:
            installs += 1
            if "--locked" not in words:
                fail(f"{where}: `{cmd}` lacks --locked (its own dependencies would float)")
            m = re.search(r"--version[= ](\S+)", cmd)
            if not m:
                fail(f"{where}: `{cmd}` lacks --version")
            else:
                v = resolve(m.group(1), where)
                if v is not None and not CONCRETE.match(v):
                    fail(f"{where}: `{cmd}` version {v!r} is not an exact X.Y.Z")

        if "rustup-init" in cmd and "--default-toolchain" in cmd:
            installs += 1
            m = re.search(r"--default-toolchain[= ](\S+)", cmd)
            v = resolve(m.group(1), where) if m else None
            if v is not None and not re.fullmatch(r"\d+\.\d+\.\d+", v):
                fail(f"{where}: the Rust toolchain {v!r} is a channel, not an exact X.Y.Z")
        if re.match(r"rustup\s+(toolchain\s+install|default|update)\b", cmd):
            installs += 1
            tail = [w for w in words[2:] if not w.startswith("-")]
            for t in tail:
                v = resolve(t, where)
                if v is not None and not re.fullmatch(r"\d+\.\d+\.\d+", v):
                    fail(f"{where}: rustup {words[1]} {v!r} is a channel, not an exact X.Y.Z")

        if re.match(r"(npm|npx|yarn|pnpm|gem|go)\s+(install|i|add|get)\b", cmd) or re.match(r"(pipx|uv)\b", cmd):
            installs += 1
            fail(f"{where}: `{words[0]} {words[1]}` is an installer this gate cannot read; add a rule for it first")

if froms == 0:
    measured_nothing(f"{dockerfile} has no FROM instruction")
if installs == 0:
    measured_nothing(f"{dockerfile} installs nothing this gate recognises; it would pass on anything")

# --- workflows ---------------------------------------------------------------
wfs = sorted(glob.glob(os.path.join(wf_dir, "*.yml")) + glob.glob(os.path.join(wf_dir, "*.yaml")))
if not wfs:
    measured_nothing(f"no workflow under {wf_dir}")
uses_seen = 0
for wf in wfs:
    for n, raw in enumerate(open(wf, encoding="utf-8"), 1):
        line = re.split(r"(?:^|\s)#", raw, maxsplit=1)[0]
        m = re.search(r"\buses:\s*([\w.-]+/[\w./-]+)@(\S+)", line)
        if m:
            uses_seen += 1
            if not re.fullmatch(r"[0-9a-f]{40}", m.group(2)):
                fail(f"{wf}:{n}: {m.group(1)}@{m.group(2)} is not pinned to a commit SHA")
        m = re.search(r"\bruns-on:\s*(\S+)", line)
        if m and m.group(1).endswith("-latest"):
            fail(f"{wf}:{n}: runs-on {m.group(1)} is a rolling label")
if uses_seen == 0:
    measured_nothing(f"no `uses:` line in {wf_dir}; the action-pin check read nothing")

if problems:
    print(f"\n{len(problems)} unpinned input(s).")
    sys.exit(1)
print(f"OK: {froms} base image(s) and {installs} install step(s) in {dockerfile}, "
      f"{uses_seen} action reference(s) in {len(wfs)} workflow(s), all pinned.")
PY
