#!/bin/sh
set -eu

scratch=$(mktemp -d "${TMPDIR:-/tmp}/asciine-metal.XXXXXX") || {
    echo 'Metal preflight: cannot create a scratch directory. Use a writable TMPDIR.' >&2
    exit 1
}
trap 'rm -rf "$scratch"' EXIT

if ! xcrun swiftc -module-cache-path "$scratch/cache" Tools/testing/MetalPreflight.swift -o "$scratch/probe"; then
    echo 'Metal preflight: could not build the runtime probe. Check the selected Xcode and scratch/cache permissions.' >&2
    exit 1
fi
"$scratch/probe"
