#!/bin/sh
exec cargo-zigbuild zig cc -- -g -fno-sanitize=all -target aarch64-linux-gnu.2.36 "$@"
