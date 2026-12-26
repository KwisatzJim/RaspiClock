#!/usr/bin/env bash
# Cross-compile on the development Mac. Only --test connects to the Pi.
set -euo pipefail
cd "$(dirname "$0")/.."
target=aarch64-unknown-linux-gnu
args=(--locked --release --target "$target.2.36" --target-dir "$PWD/target")
case "${1:-}" in
    "") [[ $# == 0 ]] || exit 2 ;;
    --test) [[ $# == 1 ]] || exit 2 ;;
    *) echo "Usage: $0 [--test]" >&2; exit 2 ;;
esac
for tool in cargo zig cargo-zigbuild; do
    command -v "$tool" >/dev/null || { echo "Missing $tool. See README.md for setup." >&2; exit 1; }
done
if [[ $# == 0 ]]; then
    cargo zigbuild "${args[@]}"
    file "target/$target/release/raspiclock"
    exit
fi

# Ask Cargo for this build's exact test executable, avoiding stale hashes.
tests=$(cargo zigbuild "${args[@]}" --tests --message-format=json-render-diagnostics |
    python3 -c '
import json, sys
paths = []
for line in sys.stdin:
    msg = json.loads(line)
    if msg.get("executable") and msg["profile"]["test"]:
        paths.append(msg["executable"])
if len(paths) != 1:
    sys.exit("Expected exactly one RaspiClock test executable")
print(paths[0])
')
digest=$(shasum -a 256 "$tests" | cut -d" " -f1)
# Keep the destination private and pin the expected hostname before uploading.
ssh_target=$(git config --local --get raspiclock.sshTarget || true)
hostname_check=$(git config --local --get raspiclock.hostname || true)
if [[ ! "$ssh_target" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ||
      ! "$hostname_check" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]]; then
    echo "Configure the SSH alias and expected hostname as described in README.md." >&2
    exit 1
fi

# Keep stdin available for the test executable.
remote=$(cat <<'REMOTE'
import hashlib, os, pathlib, shutil, socket, subprocess, sys, tempfile
if socket.gethostname() != sys.argv[-1] or os.uname().machine != "aarch64":
    sys.exit("Unexpected hostname or architecture. Expected the configured ARM64 Pi.")
with tempfile.TemporaryDirectory() as directory:
    path = pathlib.Path(directory) / "tests"
    with path.open("wb") as output:
        shutil.copyfileobj(sys.stdin.buffer, output)
    with path.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != sys.argv[1]:
            sys.exit("Test executable checksum mismatch.")
    path.chmod(0o700)
    subprocess.run([path], cwd=directory, check=True)
REMOTE
)
ssh -T -o BatchMode=yes "$ssh_target" "python3 -c '$remote' '$digest' '$hostname_check'" <"$tests"
