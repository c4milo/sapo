#!/usr/bin/env bash
#
# bundle_check.sh: check where a project that depends on sapo takes CBMC from (decision 23). It
# runs `zig build verify` in tools/bundle_check, whose options name no CBMC and no Kissat, twice:
#
# 1. PATH holds a cbmc whose --version fails. The build must take it, and the driver must stop.
# 2. PATH holds no cbmc. The build must fetch the bundle of the host, and both proofs must pass,
#    the proof under Kissat too.
#
# Each PATH also holds gcc, which CBMC runs to read the C, and no other program of the host. The
# second run needs the network the first time, unless Zig's cache holds the bundle.
#
# Usage: tools/bundle_check.sh

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
zig="$(command -v zig)"
gcc="$(command -v gcc)"
work="$(mktemp -d)"
readonly root zig gcc work
trap 'rm -rf "$work"' EXIT

mkdir "${work}/gcc" "${work}/cbmc"
ln -s "$gcc" "${work}/gcc/gcc"
printf '#!/bin/sh\necho 0.0.0\nexit 1\n' >"${work}/cbmc/cbmc"
chmod +x "${work}/cbmc/cbmc"

# Stops with the log $1 and the message $2.
fail() {
  cat "$1" >&2
  echo "bundle_check.sh: $2" >&2
  exit 1
}

cd "${root}/tools/bundle_check"

if PATH="${work}/cbmc:${work}/gcc" "$zig" build verify >"${work}/path.log" 2>&1; then
  fail "${work}/path.log" "the build did not take the cbmc on PATH"
fi
if ! grep -q "sapo: cbmc --version failed." "${work}/path.log"; then
  fail "${work}/path.log" "the driver did not name the cbmc on PATH"
fi

if ! PATH="${work}/gcc" "$zig" build verify >"${work}/bundle.log" 2>&1; then
  fail "${work}/bundle.log" "the proofs did not pass with the bundle"
fi
if ! grep -q "sapo: 2 of 2 proofs gave the result they expect" "${work}/bundle.log"; then
  fail "${work}/bundle.log" "the report does not hold both proofs"
fi
echo "bundle_check.sh: the build took the cbmc on PATH first, and else the bundle of the host"
