#!/usr/bin/env bash
#
# cbmc_bundle.sh: build the bundle that Sapo's build fetches for this machine (decisions 23, 60,
# 64, 66, 69 and 74). The bundle holds CBMC with MiniSat and CaDiCaL linked in, its goto-cc and
# goto-instrument, Kissat, and Z3. It prints the path of the archive.
#
# Usage: tools/cbmc_bundle.sh <work-dir> <output-dir>
#
# The script clones each source at its tag into an empty <work-dir> and checks the commit. It gives
# CBMC the changes of the files that cbmc_patches names. It writes
# <output-dir>/<name>.tar.xz, where the name is
# cbmc-<version>-<changes>-kissat-<version>-z3-<version>-<machine>. The changes are sapo3, and the
# machine is x86_64-linux, aarch64-linux or aarch64-macos. On Linux it compiles with zig cc for
# glibc 2.28 and links libc++ into each program, so that the programs run on an older distribution
# too. On macOS it compiles with Xcode's clang for macOS 13.3. It needs bash, git, cmake, ninja,
# make, patch, flex, bison 3, python3 and xz, and zig on Linux.

set -euo pipefail

readonly cbmc_version="6.11.0"
readonly cbmc_commit="820ff0f555b43fb78e0cd9332e498461bd14244b"
# The name of the changes that Sapo makes to this version of CBMC. Another set takes another name.
readonly cbmc_changes="sapo3"
readonly kissat_version="4.0.4"
readonly kissat_commit="8af8e56f174b778aef3aa45af9f739b2a5f492c2"
readonly z3_version="5.5.0"
readonly z3_commit="a73b5d76aeb833b3e5a7cc4be0d5d4a300994b6c"
# The oldest glibc that the Linux programs need.
readonly glibc_version="2.28"
# The oldest macOS that the macOS programs run on: the first whose C++ library has the
# std::to_chars of a floating-point number, which Z3's std::format needs.
readonly macos_version="13.3"

if [[ $# -ne 2 ]]; then
  echo "usage: cbmc_bundle.sh <work-dir> <output-dir>" >&2
  exit 2
fi
tools_dir="$(cd "$(dirname "$0")" && pwd)"
readonly tools_dir
readonly cbmc_patches=("${tools_dir}/cbmc_9161.patch" "${tools_dir}/cbmc_9164.patch"
  "${tools_dir}/cbmc_moved_pointer.patch" "${tools_dir}/cbmc_struct_cast.patch")
mkdir -p "$1" "$2"
work_dir="$(cd "$1" && pwd)"
output_dir="$(cd "$2" && pwd)"
readonly work_dir output_dir
if [[ -n "$(ls -A "$work_dir")" ]]; then
  echo "cbmc_bundle.sh: ${work_dir} is not empty" >&2
  exit 2
fi

case "$(uname -s) $(uname -m)" in
  "Linux x86_64") machine="x86_64-linux"; zig_arch="x86_64" ;;
  "Linux aarch64" | "Linux arm64") machine="aarch64-linux"; zig_arch="aarch64" ;;
  "Darwin arm64") machine="aarch64-macos"; zig_arch="" ;;
  *) echo "cbmc_bundle.sh: no bundle for $(uname -s) on $(uname -m)" >&2; exit 1 ;;
esac
readonly machine zig_arch
readonly versions="cbmc-${cbmc_version}-${cbmc_changes}-kissat-${kissat_version}-z3-${z3_version}"
readonly name="${versions}-${machine}"
readonly bundle="${work_dir}/${name}"
jobs="$(getconf _NPROCESSORS_ONLN)"
readonly jobs

# Clones the tag $2 of the repository $1 into $3, and stops when its commit is not $4.
clone() {
  git clone --quiet --depth 1 --branch "$2" "$1" "$3"
  local commit
  commit="$(git -C "$3" rev-parse HEAD)"
  if [[ "$commit" != "$4" ]]; then
    echo "cbmc_bundle.sh: $1 tag $2 is commit ${commit}, but $4 is pinned" >&2
    exit 1
  fi
}

# Writes the compilers that each build runs into ${work_dir}/compilers. Each one adds -Wno-error
# last: CBMC sets -Werror, and a newer compiler than its own CI's warns where that one did not.
write_compilers() {
  local directory="${work_dir}/compilers"
  mkdir -p "$directory"
  if [[ -n "$zig_arch" ]]; then
    local compiler
    for compiler in cc c++; do
      # zig refuses a glibc version in the target of a preprocessed .i file, which holds no
      # header for the version to choose. Its linker refuses an archive in -Wl, which CBMC's
      # link of libanalyses.a passes. It also makes __DATE__ an error, which CaDiCaL reads.
      cat >"${directory}/${compiler}" <<EOF
#!/bin/sh
target=${zig_arch}-linux-gnu.${glibc_version}
for argument in "\$@"; do
  shift
  case "\$argument" in
    *.i) target=${zig_arch}-linux-gnu ;;
    -Wl,*.a) argument="\${argument#-Wl,}" ;;
  esac
  set -- "\$@" "\$argument"
done
exec zig ${compiler} -target "\$target" "\$@" -Wno-error -Wno-date-time
EOF
    done
    printf '#!/bin/sh\nexec zig ar "$@"\n' >"${directory}/ar"
    printf '#!/bin/sh\nexec zig ranlib "$@"\n' >"${directory}/ranlib"
  else
    printf '#!/bin/sh\nexec clang "$@" -Wno-error\n' >"${directory}/cc"
    printf '#!/bin/sh\nexec clang++ "$@" -Wno-error\n' >"${directory}/c++"
    printf '#!/bin/sh\nexec ar "$@"\n' >"${directory}/ar"
    printf '#!/bin/sh\nexec ranlib "$@"\n' >"${directory}/ranlib"
    export MACOSX_DEPLOYMENT_TARGET="$macos_version"
  fi
  chmod +x "${directory}/cc" "${directory}/c++" "${directory}/ar" "${directory}/ranlib"
  export CC="${directory}/cc" CXX="${directory}/c++" AR="${directory}/ar"
  export RANLIB="${directory}/ranlib"
}

# Builds cbmc, goto-cc and goto-instrument, with MiniSat and CaDiCaL linked in, as CBMC's own
# release workflow does. CBMC's build downloads both solvers and checks each one's hash.
# NCLOSEFROM makes CaDiCaL close each descriptor itself in place of closefrom, which glibc added
# in 2.34, as CBMC's build does on macOS. CBMC never runs that code, which writes a compressed file.
build_cbmc() {
  local source="${work_dir}/cbmc"
  clone https://github.com/diffblue/cbmc.git "cbmc-${cbmc_version}" "$source" "$cbmc_commit"
  # git refuses a change that the source already has, so the patch cannot outlast its need.
  git -C "$source" apply "${cbmc_patches[@]}"
  cmake -S "$source" -B "${source}/build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" -DCMAKE_AR="$AR" \
    -DCMAKE_RANLIB="$RANLIB" -DCMAKE_CXX_FLAGS=-DNCLOSEFROM -DWITH_JBMC=OFF \
    -Denable_cbmc_tests=OFF -Dsat_impl="minisat2;cadical"
  ninja -C "${source}/build" -j "$jobs" cbmc goto-cc goto-instrument
  local program
  for program in cbmc goto-cc goto-instrument; do
    cp "${source}/build/bin/${program}" "${bundle}/bin/${program}"
  done
  cp "${source}/LICENSE" "${bundle}/licenses/cbmc.txt"
  cp "${source}/build/minisat2-src/LICENSE" "${bundle}/licenses/minisat.txt"
  cp "${source}/build/cadical-src/LICENSE" "${bundle}/licenses/cadical.txt"
}

# Builds Kissat, which CBMC runs as an external SAT solver, with its default options. Its
# configure gives -O3 only to a compiler named gcc or clang, so the script asks for it.
build_kissat() {
  local source="${work_dir}/kissat"
  clone https://github.com/arminbiere/kissat.git "rel-${kissat_version}" "$source" "$kissat_commit"
  (cd "$source" && ./configure -O3 && make -C build -j "$jobs" kissat)
  cp "${source}/build/kissat" "${bundle}/bin/kissat"
  cp "${source}/LICENSE" "${bundle}/licenses/kissat.txt"
}

# Builds Z3, which CBMC runs as an external SMT solver (decision 60), with its library linked into
# the program. Its build writes C++ with python3, and asks git for the commit unless told not to.
build_z3() {
  local source="${work_dir}/z3"
  clone https://github.com/Z3Prover/z3.git "z3-${z3_version}" "$source" "$z3_commit"
  cmake -S "$source" -B "${source}/build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" -DCMAKE_AR="$AR" \
    -DCMAKE_RANLIB="$RANLIB" -DBUILD_SHARED_LIBS=OFF \
    -DZ3_INCLUDE_GIT_HASH=OFF -DZ3_INCLUDE_GIT_DESCRIBE=OFF
  ninja -C "${source}/build" -j "$jobs" shell
  cp "${source}/build/z3" "${bundle}/bin/z3"
  cp "${source}/LICENSE.txt" "${bundle}/licenses/z3.txt"
}

# Stops when the program $1 does not print $2 for --version.
check_version() {
  local printed
  printed="$("${bundle}/bin/$1" --version 2>&1 | head -n 1)"
  if [[ "$printed" != *"$2"* ]]; then
    echo "cbmc_bundle.sh: $1 --version prints '${printed}', not $2" >&2
    exit 1
  fi
}

# Stops when CBMC cannot prove a small claim with each solver. A .i file skips the C
# preprocessor, which the bundle does not hold.
check_solvers() {
  local claim="${work_dir}/claim.i"
  printf 'int main(void) { unsigned x; __CPROVER_assert(x * 0u == 0u, "zero"); return 0; }\n' \
    >"$claim"
  local solver
  for solver in "--sat-solver minisat2" "--sat-solver cadical" \
    "--external-sat-solver ${bundle}/bin/kissat" \
    "--z3 --external-smt2-solver ${bundle}/bin/z3"; do
    # CBMC exits 0 only when it proves each claim.
    # shellcheck disable=SC2086 # each solver is its options and their values
    if ! "${bundle}/bin/cbmc" "$claim" $solver >"${work_dir}/claim.log" 2>&1; then
      cat "${work_dir}/claim.log" >&2
      echo "cbmc_bundle.sh: cbmc does not prove a claim with ${solver}" >&2
      exit 1
    fi
  done
}

# Stops when CBMC cannot write the trace of an array whose items Z3 gives no value (decision 64).
# CBMC 6.11.0 without tools/cbmc_9161.patch aborts here.
check_trace() {
  local claim="${work_dir}/trace.i" status=0
  cat >"$claim" <<'EOF'
void *malloc(unsigned long size);
void *memset(void *target, int byte, unsigned long len);
unsigned long any(void);
int main(void) {
  unsigned long size = any(), len = any();
  __CPROVER_assume(size > 0 && size <= 4 && len <= size);
  unsigned char *memory = malloc(size);
  __CPROVER_assume(memory != 0);
  memset(memory, 1, len);
  __CPROVER_assert(memory[size - 1] == 1, "false when len is less than size");
  return 0;
}
EOF
  "${bundle}/bin/cbmc" "$claim" --json-ui --trace --z3 --external-smt2-solver "${bundle}/bin/z3" \
    >"${work_dir}/trace.json" 2>"${work_dir}/trace.log" || status=$?
  # CBMC exits 10 when a claim fails, as this one must.
  if [[ $status -ne 10 ]] || ! python3 -m json.tool "${work_dir}/trace.json" >/dev/null; then
    tail -n 40 "${work_dir}/trace.log" >&2
    echo "cbmc_bundle.sh: cbmc writes no trace of an array under Z3, and exits ${status}" >&2
    exit 1
  fi
}

# Stops when CBMC fails correct code whose loop, with an invariant, calls a function that holds a
# loop with none (decision 66). CBMC 6.11.0 without tools/cbmc_9164.patch fails each write to `sum`
# and `index` here. goto-instrument reads the C of CBMC's library with a gcc from PATH, so the check
# puts one there that runs the compiler of the builds.
check_inner_loop() {
  local claim="${work_dir}/inner_loop" programs="${work_dir}/gcc:${PATH}"
  mkdir -p "${work_dir}/gcc"
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$CC" >"${work_dir}/gcc/gcc"
  chmod +x "${work_dir}/gcc/gcc"
  cat >"${claim}.i" <<'EOF'
unsigned add(unsigned count) {
  unsigned sum = 0;
  for (unsigned index = 0; index < count; index++) sum += index;
  return sum;
}
int main(void) {
  unsigned passes, last = 0, pass = 0;
  while (pass < passes)
    __CPROVER_loop_invariant(pass <= passes && last <= 1)
  {
    last = add(2);
    pass++;
  }
  __CPROVER_assert(last <= 1, "the sum of 0 and 1 is at most 1");
  return 0;
}
EOF
  if ! {
    PATH="$programs" "${bundle}/bin/goto-cc" -o "${claim}.goto" "${claim}.i" &&
      PATH="$programs" "${bundle}/bin/goto-instrument" --dfcc main --apply-loop-contracts \
        "${claim}.goto" "${claim}.checked.goto" &&
      PATH="$programs" "${bundle}/bin/cbmc" --unwind 3 --unwinding-assertions \
        "${claim}.checked.goto"
  } >"${claim}.log" 2>&1; then
    tail -n 40 "${claim}.log" >&2
    echo "cbmc_bundle.sh: cbmc does not prove a loop that calls a function with a loop" >&2
    exit 1
  fi
}

# Stops when CBMC loses a write through a pointer that comes from an integer on one of two paths
# (decision 74). CBMC 6.11.0 without tools/cbmc_moved_pointer.patch gives both claims the wrong
# verdict.
check_moved_pointer() {
  local claim="${work_dir}/moved_pointer.i"
  cat >"$claim" <<'EOF'
int main(void) {
  _Bool refused;
  unsigned char buffer[8] = {0}, *target = buffer;
  int stops;
  if (refused) {
    stops = 1;
  } else {
    target = (unsigned char *)((unsigned long)target + 4);
    stops = 0;
  }
  if (stops) return 0;
  *target = 1;
  __CPROVER_assert(buffer[4] == 1, "true: the write is in byte 4");
  __CPROVER_assert(buffer[4] == 0, "false: byte 4 stays");
  return 0;
}
EOF
  check_true_and_false "$claim" "a write through a pointer that comes from an integer"
}

# Stops when CBMC has no verdict under Z3 for a read of a struct as another struct type (decision
# 69). CBMC 6.11.0 without tools/cbmc_struct_cast.patch aborts here.
check_struct_cast() {
  local claim="${work_dir}/struct_cast.i"
  cat >"$claim" <<'EOF'
struct one { unsigned char a[4]; };
struct two { unsigned char a[4]; };
static const struct one first = {{ 1, 2, 3, 4 }};
static const struct one second = {{ 5, 2, 7, 8 }};
int main(void) {
  _Bool takes_first;
  const struct one *pointer = takes_first ? &first : &second;
  struct two value = *(const struct two *)pointer;
  __CPROVER_assert(value.a[1] == 2, "true: the two agree in the second byte");
  __CPROVER_assert(value.a[0] == 1, "false: the two differ in the first byte");
  return 0;
}
EOF
  check_true_and_false "$claim" "a read of a struct as another struct type under Z3" \
    --z3 --external-smt2-solver "${bundle}/bin/z3"
}

# Stops when CBMC, with the options after $2, does not prove the first claim of the C file $1, or
# does not refute the second one. $2 names what the claims are about.
check_true_and_false() {
  local claim="$1" about="$2" property expected status
  shift 2
  for property in 1 2; do
    # CBMC exits 0 when it proves the claim, and 10 when the claim fails.
    expected=$((property == 1 ? 0 : 10))
    status=0
    "${bundle}/bin/cbmc" "$claim" --property "main.assertion.${property}" "$@" \
      >"${claim}.log" 2>&1 || status=$?
    if [[ $status -ne $expected ]]; then
      tail -n 40 "${claim}.log" >&2
      echo "cbmc_bundle.sh: claim ${property} of ${about}: cbmc exits ${status}, not ${expected}" >&2
      exit 1
    fi
  done
}

# Stops when a Linux program needs a glibc newer than glibc_version or a C++ library of the
# host, or when a macOS program needs a macOS newer than macos_version.
check_libraries() {
  local program
  for program in "${bundle}"/bin/*; do
    if [[ -n "$zig_arch" ]]; then
      check_linux_libraries "$program"
    else
      local minos newest
      minos="$(otool -l "$program" | awk '/LC_BUILD_VERSION/ { found = 1 }
        found && $1 == "minos" { print $2; found = 0 }')"
      newest="$(printf '%s\n%s\n' "$minos" "$macos_version" | sort -V | tail -n 1)"
      if [[ -z "$minos" || "$newest" != "$macos_version" ]]; then
        echo "cbmc_bundle.sh: ${program} needs macOS ${minos}, newer than ${macos_version}" >&2
        exit 1
      fi
    fi
  done
}

# Stops when the Linux program $1 needs a glibc newer than glibc_version or a C++ library of
# the host.
check_linux_libraries() {
  local needed newest
  needed="$(readelf -d "$1" | grep NEEDED || true)"
  if grep -q 'libstdc++\|libc++\|libgcc_s' <<<"$needed"; then
    echo "cbmc_bundle.sh: $1 needs a C++ library of the host: ${needed}" >&2
    exit 1
  fi
  newest="$( (objdump -T "$1" | grep -o 'GLIBC_[0-9.]*' | sed 's/GLIBC_//' || true
    echo "$glibc_version") | sort -V | tail -n 1)"
  if [[ "$newest" != "$glibc_version" ]]; then
    echo "cbmc_bundle.sh: $1 needs glibc ${newest}, newer than ${glibc_version}" >&2
    exit 1
  fi
}

# Writes the bundle's README, which names each source and how the script built it.
write_readme() {
  cat >"${bundle}/README" <<EOF
CBMC ${cbmc_version}, Kissat ${kissat_version} and Z3 ${z3_version} for ${machine}, as Sapo's
build fetches them.

bin/cbmc, bin/goto-cc and bin/goto-instrument: CBMC ${cbmc_version}, with MiniSat 2.2.1 and
  CaDiCaL 3.0.0 linked in. Source: https://github.com/diffblue/cbmc, commit
  ${cbmc_commit}, with four changes of Sapo's repository:
  tools/cbmc_9161.patch, a part of https://github.com/diffblue/cbmc/pull/9161, lets CBMC write the
  trace of an array whose items Z3 gives no value. tools/cbmc_9164.patch, a part of
  https://github.com/diffblue/cbmc/pull/9164, lets a loop with an invariant call a function that
  holds a loop with none. tools/cbmc_moved_pointer.patch keeps each write through a pointer that
  comes from an integer on one of two paths. tools/cbmc_struct_cast.patch lets Z3 read a struct as
  another struct type.
bin/kissat: Kissat ${kissat_version}. Source: https://github.com/arminbiere/kissat, commit
  ${kissat_commit}.
bin/z3: Z3 ${z3_version}. Source: https://github.com/Z3Prover/z3, commit
  ${z3_commit}.

tools/cbmc_bundle.sh in https://github.com/c4milo/sapo built the bundle. licenses/ holds the
license of each program and of each solver that CBMC links.
EOF
}

mkdir -p "${bundle}/bin" "${bundle}/licenses"
write_compilers
build_kissat
build_z3
build_cbmc
strip "${bundle}"/bin/*
check_version cbmc "$cbmc_version"
check_version goto-cc "$cbmc_version"
check_version goto-instrument "$cbmc_version"
check_version kissat "$kissat_version"
check_version z3 "$z3_version"
check_solvers
check_trace
check_inner_loop
check_moved_pointer
check_struct_cast
check_libraries
write_readme
COPYFILE_DISABLE=1 tar -C "$work_dir" -cJf "${output_dir}/${name}.tar.xz" "$name"
echo "${output_dir}/${name}.tar.xz"
