#!/usr/bin/env python3
"""Compares the C preprocessor that sapo runs, gcc -E, with zig cc -E (decision 24).

CBMC runs `gcc` from PATH: to ask its version, and to preprocess its own C library, with `-m64`
for x86-64. The driver runs it for the C of each proof. This tool runs each `sapo verify` command
of `zig build examples` in three ways:

- gcc: no gcc of this tool's, as sapo runs now.
- gcc-no-m64: a gcc first on PATH drops `-m64`, and runs the host's gcc.
- zig-only: a gcc first on PATH runs `zig cc`, for the target that CBMC's macros name, for each
  call. So no call reaches the host's gcc.

It writes <out-dir>/report.md: each report line of a proof that differs from the report of
gcc-no-m64, with the times and the memory left out, and for each .i file the lines of the proofs'
code that differ between gcc-no-m64 and zig-only. It exits 1 when a report of zig-only differs,
and 0 when each one is the same.

Usage: tools/preprocessor_compare.py <out-dir>
"""

import collections
import difflib
import os
import pathlib
import re
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
WAYS = ("gcc", "gcc-no-m64", "zig-only")
# The way that each other way is compared with: the host's gcc without the flag that a gcc for
# another architecture refuses.
BASELINE = "gcc-no-m64"
# The most distinct lines of the proofs' code that the report lists.
DISTINCT_LINES_MAX = 40
# The seconds that one sapo verify command may take.
COMMAND_TIMEOUT_SECONDS = 3600

SHIM = """#!/usr/bin/env bash
# The gcc of tools/preprocessor_compare.py. SAPO_COMPARE_WAY names the way.
set -euo pipefail
if [ "$SAPO_COMPARE_WAY" = gcc-no-m64 ]; then
  arguments=()
  for argument in "$@"; do
    if [ "$argument" != -m64 ]; then arguments+=("$argument"); fi
  done
  exec "$SAPO_COMPARE_GCC" "${arguments[@]}"
fi
case " $* " in
  *" -D__aarch64__ "*) exec "$SAPO_COMPARE_ZIG" cc -target aarch64-linux-gnu "$@" ;;
  *" -D__x86_64__ "*) exec "$SAPO_COMPARE_ZIG" cc -target x86_64-linux-gnu "$@" ;;
  *) exec "$SAPO_COMPARE_ZIG" cc "$@" ;;
esac
"""


def verify_commands():
    """The sapo verify commands of zig build examples, which it also runs once. The build can fail,
    as it does on a host whose gcc refuses -m64: the commands it printed are still each one."""
    result = subprocess.run(
        ["zig", "build", "examples", "--verbose"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=False,
    )
    commands = []
    for line in result.stderr.splitlines():
        if " verify " in line and line.startswith("./") and line not in commands:
            commands.append(line)
    if not commands:
        sys.exit(f"zig build examples printed no sapo verify command:\n{result.stderr[-4000:]}")
    return commands


def normalized(text):
    """The report lines of a run without its times, its memory and its waits for memory."""
    lines = []
    for line in text.splitlines():
        if "for memory that other runs of sapo hold" in line:
            continue
        line = re.sub(r" in [0-9.]+ s", "", line)
        line = re.sub(r", [0-9]+ MiB", "", line)
        lines.append(line)
    return lines


def work_of(command):
    """The --work directory of a sapo verify command."""
    return pathlib.Path(re.search(r"--work=(\S+)", command).group(1))


def run_way(way, command, shim_dir, out_dir, index):
    """Runs one command in one way. Returns its exit status and its report lines."""
    work = work_of(command)
    for stale in work.glob("*.i"):
        stale.unlink()
    environment = dict(os.environ)
    if way != "gcc":
        environment["PATH"] = f"{shim_dir}{os.pathsep}{environment['PATH']}"
    environment["SAPO_COMPARE_WAY"] = way
    result = subprocess.run(
        command,
        shell=True,
        cwd=ROOT,
        env=environment,
        capture_output=True,
        text=True,
        timeout=COMMAND_TIMEOUT_SECONDS,
    )
    kept = out_dir / way / str(index)
    kept.mkdir(parents=True, exist_ok=True)
    for preprocessed in work.glob("*.i"):
        shutil.copy(preprocessed, kept / preprocessed.name)
    (kept / "report.txt").write_text(result.stdout + result.stderr)
    return result.returncode, normalized(result.stdout + result.stderr)


def code_lines(path):
    """The lines of a .i file that come from the proofs' code, not from a header."""
    lines = []
    in_header = False
    for line in path.read_text(errors="replace").splitlines():
        marker = re.match(r'#\s*\d+\s+"([^"]*)"', line)
        if marker:
            name = marker.group(1)
            in_header = name.endswith(".h") or name.startswith("<")
            continue
        if in_header or not line.strip():
            continue
        lines.append(" ".join(line.split()))
    return lines


def compare_preprocessed(out_dir, index, distinct):
    """Counts the .i files of one command, and the lines of their code that differ."""
    files = same = changed_lines = 0
    for gcc_file in sorted((out_dir / BASELINE / str(index)).glob("*.i")):
        zig_file = out_dir / "zig-only" / str(index) / gcc_file.name
        if not zig_file.exists():
            continue
        files += 1
        before = code_lines(gcc_file)
        after = code_lines(zig_file)
        if before == after:
            same += 1
            continue
        for line in difflib.unified_diff(before, after, lineterm="", n=0):
            if line.startswith(("---", "+++", "@@")):
                continue
            changed_lines += 1
            distinct[line] += 1
    return files, same, changed_lines


def module_of(command):
    """The proof file and the architecture of a command, for the report."""
    module = re.search(r"--module=(\S+)", command).group(1)
    return pathlib.Path(module).name


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    out_dir = pathlib.Path(sys.argv[1]).resolve()
    shutil.rmtree(out_dir, ignore_errors=True)
    shim_dir = out_dir / "shim"
    shim_dir.mkdir(parents=True)
    (shim_dir / "gcc").write_text(SHIM)
    (shim_dir / "gcc").chmod(0o755)
    os.environ["SAPO_COMPARE_GCC"] = shutil.which("gcc") or sys.exit("no gcc on PATH")
    os.environ["SAPO_COMPARE_ZIG"] = shutil.which("zig") or sys.exit("no zig on PATH")

    commands = verify_commands()
    report = [f"# gcc -E and zig cc -E on {len(commands)} runs of sapo verify", "", f"Exit statuses: {' / '.join(WAYS)}.", ""]
    differ = 0
    distinct = collections.Counter()
    totals = [0, 0, 0]
    for index, command in enumerate(commands):
        results = {way: run_way(way, command, shim_dir, out_dir, index) for way in WAYS}
        files, same, changed = compare_preprocessed(out_dir, index, distinct)
        totals = [totals[0] + files, totals[1] + same, totals[2] + changed]
        report.append(f"- run {index}, {module_of(command)}: exit {' / '.join(str(results[way][0]) for way in WAYS)}, "
                      f"{same} of {files} .i files with the same code, {changed} lines of code differ")
        for way in WAYS:
            if way == BASELINE or results[way] == results[BASELINE]:
                continue
            differ += way == "zig-only"
            report.append(f"  - {way} gives another report than {BASELINE}:")
            report.append("    ```text")
            diff = difflib.unified_diff(results[BASELINE][1], results[way][1], lineterm="", n=0)
            report.extend(f"    {line}" for line in diff if not line.startswith(("---", "+++")))
            report.append("    ```")
    report += [
        "",
        f"Reports of zig-only that differ from {BASELINE}'s: {differ}.",
        f"The .i files: {totals[1]} of {totals[0]} with the same code, {totals[2]} lines of code differ.",
        "",
        f"The distinct lines of code that differ, the most common first, at most {DISTINCT_LINES_MAX}:",
        "",
        "```text",
    ]
    report.extend(f"{count:6} {line[:160]}" for line, count in distinct.most_common(DISTINCT_LINES_MAX))
    report.append("```")
    (out_dir / "report.md").write_text("\n".join(report) + "\n")
    print("\n".join(report))
    return 1 if differ else 0


if __name__ == "__main__":
    sys.exit(main())
