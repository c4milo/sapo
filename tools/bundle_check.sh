#!/usr/bin/env bash
#
# bundle_check.sh: check where a project that depends on Sapo takes CBMC, Kissat and Z3 from
# (decision 23). The project, tools/bundle_check, holds the step of the README's Install, whose
# options name none of the three. The script runs `zig build verify` there:
#
# 1. PATH holds a cbmc whose --version fails. The build must take it, and the driver must stop.
# 2. PATH holds no cbmc. The build must fetch the bundle of the host, and each proof must
#    pass, those under Kissat and Z3 too. The step must also run the replay test of the proof file.
# 3. PATH holds a cbmc that runs, with no Kissat and no Z3. The build must take that cbmc, and the
#    two solvers from the bundle, and each proof must pass.
# 4. `zig build verify -- kissat` must prove only the proof whose name holds kissat, and run no
#    replay test. `zig build verify -- no_such` must stop the build before any run of CBMC
#    (decision 37).
# 5. PATH holds a cbmc that sleeps. The script ends the zig of a build with --watch, which waits for a
#    change of a file after its steps, with SIGKILL. The cbmc and the build runner must end too
#    (decision 75).
#
# Then a copy of the project names Sapo with the README's entry of build.zig.zon, with this commit
# and an unfetched hash in place of its placeholders. With no package on hand, `zig build --help`
# must stop on the lazy entry. So the entry parses, its `.lazy = true` holds, and the README's step
# asks for Sapo whatever step the build runs.
#
# Each PATH is the host's PATH without each directory that holds a cbmc, a kissat, a z3 or a zig, so
# the driver must take zig from the build (decision 25). A gcc that fails is first on each PATH.
# CBMC runs the driver's gcc, which runs zig cc, so no run may start that gcc. The second run needs
# the network unless zig-pkg in tools/bundle_check holds the bundle.
#
# Usage: tools/bundle_check.sh

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
zig="$(command -v zig)"
work="$(mktemp -d)"
readonly root zig work
trap 'rm -rf "$work"' EXIT

mkdir "${work}/gcc" "${work}/cbmc" "${work}/own" "${work}/slow"
printf '#!/bin/sh\necho "gcc $*" >>"%s/gcc.log"\nexit 1\n' "$work" >"${work}/gcc/gcc"
printf '#!/bin/sh\necho 0.0.0\nexit 1\n' >"${work}/cbmc/cbmc"
printf '#!/bin/sh\necho $$ >"%s/slow.new" && mv "%s/slow.new" "%s/slow.pid"\nexec sleep 300\n' \
  "$work" "$work" "$work" >"${work}/slow/cbmc"
chmod +x "${work}/gcc/gcc" "${work}/cbmc/cbmc" "${work}/slow/cbmc"

# Prints the host's PATH without each directory that holds a cbmc, a kissat, a z3 or a zig.
path_without_programs() {
  local directories directory kept=""
  IFS=: read -ra directories <<<"$PATH"
  for directory in "${directories[@]}"; do
    if [[ -n "$directory" && ! -x "${directory}/cbmc" && ! -x "${directory}/kissat" &&
      ! -x "${directory}/z3" && ! -x "${directory}/zig" ]]; then
      kept="${kept:+${kept}:}${directory}"
    fi
  done
  echo "$kept"
}

# Prints the hash that the root's build.zig.zon pins for the bundle of the host.
bundle_hash() {
  local machine system
  machine="$(uname -m)"
  system="$(uname -s)"
  awk -v name=".cbmc_${machine/#arm64/aarch64}_${system/#Darwin/macos} = " '
    index(tolower($0), tolower(name)) { inside = 1 }
    inside && /\.hash = / { split($0, parts, "\""); print parts[2]; exit }' "${root}/build.zig.zon"
}

# Writes to ${work}/own a cbmc, a goto-cc and a goto-instrument that log their name to
# ${work}/own.log and run the program of the bundle.
write_own_cbmc() {
  local bundle program
  bundle="${root}/tools/bundle_check/zig-pkg/$(bundle_hash)/bin"
  for program in cbmc goto-cc goto-instrument; do
    printf '#!/bin/sh\necho %s >>"%s/own.log"\nexec "%s/%s" "$@"\n' \
      "$program" "$work" "$bundle" "$program" >"${work}/own/${program}"
    chmod +x "${work}/own/${program}"
  done
}

# A hash in the form that zig fetch writes, which no package has. The check fetches no package.
readonly unfetched_hash="sapo-0.0.0-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"

# Prints the README's entry of build.zig.zon: the lines of the Zig block after its mark.
readme_entry() {
  awk '/<!-- not an excerpt: zig fetch writes/ { marked = 1; next }
    marked && /```zig/ { inside = 1; next }
    inside && /```/ { exit }
    inside { print }' "${root}/README.md"
}

# Writes a copy of tools/bundle_check to $1 whose build.zig.zon names Sapo with the README's entry.
write_entry_project() {
  local entry line commit
  local commit_placeholder='<commit>' hash_placeholder='<the hash that zig fetch wrote>'
  commit="$(git -C "$root" rev-parse HEAD)"
  entry="$(readme_entry)"
  entry="${entry//"$commit_placeholder"/$commit}"
  entry="${entry//"$hash_placeholder"/$unfetched_hash}"
  mkdir "$1"
  cp -R "${root}/tools/bundle_check/build.zig" "${root}/tools/bundle_check/src" "$1/"
  while IFS= read -r line; do
    if [[ "$line" == *'.sapo = .{ .path = '* ]]; then
      printf '%s\n' "$entry"
    else
      printf '%s\n' "$line"
    fi
  done <"${root}/tools/bundle_check/build.zig.zon" >"$1/build.zig.zon"
}

# Whether process $1 still runs. A process that ended can wait for its parent to read its status.
runs() {
  local state
  state="$(ps -o stat= -p "$1")" && [[ "$state" != Z* ]]
}

# Waits up to $1 s until the command given after it is true.
wait_until() {
  local tries most=$(($1 * 10))
  shift
  for ((tries = 0; tries < most; tries++)); do
    if "$@"; then return 0; fi
    sleep 0.1
  done
  return 1
}

slow_cbmc_ended() { ! runs "$(cat "${work}/slow.pid")"; }

runner_ended() { ! runs "$runner"; }

# Stops with the log $1 and the message $2.
fail() {
  cat "$1" >&2
  echo "bundle_check.sh: $2" >&2
  exit 1
}

host_path="$(path_without_programs)"
readonly host_path
for program in cbmc kissat z3 zig; do
  if PATH="${work}/gcc:${host_path}" command -v "$program" >"${work}/which.log"; then
    fail "${work}/which.log" "PATH still holds a ${program}"
  fi
done

cd "${root}/tools/bundle_check"

if PATH="${work}/cbmc:${work}/gcc:${host_path}" "$zig" build verify >"${work}/path.log" 2>&1; then
  fail "${work}/path.log" "the build did not take the cbmc on PATH"
fi
if ! grep -q "sapo: cbmc --version failed." "${work}/path.log"; then
  fail "${work}/path.log" "the driver did not name the cbmc on PATH"
fi

if ! PATH="${work}/gcc:${host_path}" "$zig" build verify --summary all >"${work}/bundle.log" 2>&1; then
  fail "${work}/bundle.log" "the proofs did not pass with the bundle"
fi
if ! grep -q "sapo: 6 of 6 proofs gave the result they expect" "${work}/bundle.log"; then
  fail "${work}/bundle.log" "the report does not hold each proof"
fi
if ! grep -q -- "- sapo replay 1 pass (1 total)" "${work}/bundle.log"; then
  fail "${work}/bundle.log" "the step did not run the replay test"
fi

write_own_cbmc
if ! PATH="${work}/own:${work}/gcc:${host_path}" "$zig" build verify >"${work}/solvers.log" 2>&1; then
  fail "${work}/solvers.log" "the proofs did not pass with a cbmc on PATH and the solvers of the bundle"
fi
if ! grep -q "sapo: 6 of 6 proofs gave the result they expect" "${work}/solvers.log"; then
  fail "${work}/solvers.log" "the report does not hold each proof with a cbmc on PATH"
fi
if ! grep -q "^cbmc$" "${work}/own.log"; then
  fail "${work}/solvers.log" "the build did not take the cbmc on PATH beside the solvers of the bundle"
fi

if ! PATH="${work}/gcc:${host_path}" "$zig" build verify --summary all -- kissat >"${work}/name.log" 2>&1; then
  fail "${work}/name.log" "the proofs did not pass with a name"
fi
if ! grep -q "sapo: 1 of 1 proofs gave the result they expect" "${work}/name.log"; then
  fail "${work}/name.log" "a name did not narrow the proofs to one"
fi
if ! grep -q -- "- sapo replay success" "${work}/name.log"; then
  fail "${work}/name.log" "a name did not filter the replay test"
fi
if PATH="${work}/gcc:${host_path}" "$zig" build verify -- no_such >"${work}/no-name.log" 2>&1; then
  fail "${work}/no-name.log" "the build passed with a name that matches no proof"
fi
if ! grep -q "sapo: no proof of the build matches no_such" "${work}/no-name.log" ||
  grep -q "proofs gave the result they expect" "${work}/no-name.log"; then
  fail "${work}/no-name.log" "the check of the names did not stop the build before CBMC"
fi

PATH="${work}/slow:${work}/gcc:${host_path}" "$zig" build verify --watch >"${work}/slow.log" 2>&1 &
build=$!
if ! wait_until 60 test -e "${work}/slow.pid"; then
  kill -KILL "$build"
  fail "${work}/slow.log" "the build did not start the cbmc on PATH that sleeps"
fi
runner="$(pgrep -P "$build")"
kill -KILL "$build"
wait "$build" 2>/dev/null || true
# The driver stops a cbmc that prints no version in 30 s, so a longer wait would show nothing.
if ! wait_until 5 slow_cbmc_ended; then
  kill -KILL "$(cat "${work}/slow.pid")"
  fail "${work}/slow.log" "cbmc went on after the zig of its build ended"
fi
if ! wait_until 5 runner_ended; then
  kill -KILL "$runner"
  fail "${work}/slow.log" "the build runner went on after its zig ended"
fi

write_entry_project "${work}/entry"
if ! grep -q "#$(git -C "$root" rev-parse HEAD)\"" "${work}/entry/build.zig.zon" ||
  ! grep -q "\"${unfetched_hash}\"" "${work}/entry/build.zig.zon"; then
  fail "${work}/entry/build.zig.zon" "the README's entry of build.zig.zon lost a placeholder"
fi
mkdir "${work}/no-packages"
cd "${work}/entry"
if PATH="${work}/gcc:${host_path}" "$zig" build --help --system "${work}/no-packages" >"${work}/entry.log" 2>&1; then
  fail "${work}/entry.log" "a build of the README's step ran with no package of Sapo"
fi
if ! grep -q "lazy dependency package not found: .*${unfetched_hash}" "${work}/entry.log"; then
  fail "${work}/entry.log" "Zig did not read the README's entry as a lazy package of Sapo"
fi

if [[ -e "${work}/gcc.log" ]]; then
  fail "${work}/gcc.log" "a run started the gcc on PATH"
fi
echo "bundle_check.sh: the README's step took the cbmc on PATH first, and else the bundle of the host, which also gives the solvers that PATH lacks, with no gcc, its names narrow the proofs, its cbmc ends with zig, and its entry is lazy"
