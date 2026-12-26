#!/usr/bin/env bash
# Cargo also uses the target runner for "cargo run". Never launch the GUI here.
set -euo pipefail
tests=$1
shift
if [[ ! "$tests" =~ (^|/)(deps|build/raspiclock/[0-9a-f]+/out)/raspiclock-[0-9a-f]+$ || ! -f "$tests" ]]; then
    echo "Only RaspiClock unit tests can run remotely. Use deploy-pi.sh for releases." >&2
    exit 1
fi
tests="$(cd "$(dirname "$tests")" && pwd)/$(basename "$tests")"
cd "$(dirname "$0")/.."
# Encode arguments as data so neither login shell interprets test filters.
filters=$(python3 -c 'import base64,json,sys; print(base64.b64encode(json.dumps(sys.argv[1:]).encode()).decode())' "$@")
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
import base64, json, hashlib, os, pathlib, shutil, socket, subprocess, sys, tempfile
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
    args = json.loads(base64.b64decode(sys.argv[2]))
    sys.exit(subprocess.run([path, *args], cwd=directory).returncode)
REMOTE
)
ssh -T -o BatchMode=yes "$ssh_target" "python3 -c '$remote' '$digest' '$filters' '$hostname_check'" <"$tests"
