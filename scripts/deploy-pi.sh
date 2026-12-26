#!/bin/bash
set -euo pipefail

case "${1:-}" in
    --check|--install|--rollback) mode=$1 ;;
    *) echo "Usage: $0 --check | --install | --rollback" >&2; exit 2 ;;
esac
if [[ $# != 1 ]]; then
    echo "Expected exactly one deployment option." >&2
    exit 2
fi

project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project"
input=/dev/null
checksum=none
if [[ "$mode" != --rollback ]]; then
    input="$project/target/aarch64-unknown-linux-gnu/release/raspiclock"
    if [[ ! -f "$input" ]]; then
        echo "Build the Linux ARM64 release first. Missing $input" >&2
        exit 1
    fi
    checksum=$(shasum -a 256 "$input")
    checksum=${checksum%% *}
fi

# Keep the destination private and pin the expected hostname before uploading.
ssh_target=$(git config --local --get raspiclock.sshTarget || true)
hostname_check=$(git config --local --get raspiclock.hostname || true)
if [[ ! "$ssh_target" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ||
      ! "$hostname_check" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]]; then
    echo "Configure the SSH alias and expected hostname as described in README.md." >&2
    exit 1
fi

# Send the program as a quoted command and reserve stdin for the binary.
remote=$(cat <<'PY'
import fcntl
import hashlib
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile

mode, expected = sys.argv[1:3]
if socket.gethostname() != sys.argv[-1] or os.uname().machine != "aarch64":
    sys.exit("Unexpected hostname or architecture. Expected the configured ARM64 Pi.")

release = Path.home() / "RaspiClock/target/release"
active = release / "raspiclock"
previous = release / "raspiclock.previous"
loader = "/lib/ld-linux-aarch64.so.1"

def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

# Lock the existing directory for the entire operation. Stage on the same
# filesystem so switching the executable takes one atomic rename.
directory = os.open(release, os.O_RDONLY | os.O_DIRECTORY)
fcntl.flock(directory, fcntl.LOCK_EX)
if active.is_symlink() or (active.exists() and not active.is_file()):
    sys.exit("Invalid installed RaspiClock path.")
if mode != "--rollback" and not os.access(active, os.X_OK):
    sys.exit("Missing or invalid installed RaspiClock executable.")
with tempfile.TemporaryDirectory(dir=release) as scratch:
    candidate = Path(scratch) / "raspiclock"
    if mode == "--rollback":
        if previous.is_symlink() or not previous.is_file():
            sys.exit("No previous release available for rollback.")
        os.link(previous, candidate)
    else:
        with candidate.open("wb") as stream:
            shutil.copyfileobj(sys.stdin.buffer, stream)
        if digest(candidate) != expected:
            sys.exit("SHA-256 mismatch. Deployment stopped.")
        candidate.chmod(0o755)

    if not os.access(candidate, os.X_OK):
        sys.exit("Candidate lacks execute permission.")
    with candidate.open("rb") as stream:
        header = stream.read(20)
    if header[:6] != b"\x7fELF\x02\x01" or header[18:20] != b"\xb7\x00":
        sys.exit("Expected a 64-bit ARM Linux executable.")
    subprocess.run([loader, "--verify", candidate], check=True)
    subprocess.run([loader, "--list", candidate], check=True)
    checksum = digest(candidate)
    print("Verified SHA-256", checksum)
    if mode == "--check":
        print("Check passed.")
    elif os.access(active, os.X_OK) and digest(active) == checksum:
        print("This release is already installed.")
    else:
        if mode == "--install":
            backup = Path(scratch) / "previous"
            os.link(active, backup)
            os.replace(backup, previous)
        os.replace(candidate, active)
        print("RaspiClock will use this release on the next launch.")
PY
)
ssh -T -o BatchMode=yes "$ssh_target" "python3 -c '$remote' '$mode' '$checksum' '$hostname_check'" < "$input"
