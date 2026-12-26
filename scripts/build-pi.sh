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
exec ./scripts/pi-tests.sh "$tests"
