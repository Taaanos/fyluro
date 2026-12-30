#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

function usage() {
    cat <<'EOF'
Run e2e test scripts in scripts/.

Usage:
  scripts/run-e2e-tests.sh [--jobs <n>] [--quiet] [--skip-disk-images]
  scripts/run-e2e-tests.sh -h

Independent CLI E2E scripts run in parallel (up to --jobs).
app-e2e-launcher-test.sh runs sequentially because it manages its own workers.
Disk-image scripts (hdiutil) run sequentially last to avoid mount contention.

Options:
  --jobs <n>          Max parallel CLI E2E scripts (default: 4).
  --quiet             Suppress output from passing scripts. Keep logs in .tmp/e2e-logs/.
  --skip-disk-images  Skip scripts that require hdiutil/Disk Arbitration and mark them SKIP.
  -h, --help          Show this help.
EOF
}

jobs=4
quiet=0
skip_disk_images=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --jobs)
            shift
            [[ $# -gt 0 && "$1" == <-> && "$1" -ge 1 ]] || release_die "--jobs requires an integer >= 1"
            jobs="$1"
            ;;
        --quiet)
            quiet=1
            ;;
        --skip-disk-images)
            skip_disk_images=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            release_die "unknown argument: $1"
            ;;
    esac
    shift
done

release_ensure_source_card_fixtures

typeset -a e2e_scripts
e2e_scripts=("$RELEASE_REPO_ROOT"/scripts/*e2e*-test.sh(N))

if (( ${#e2e_scripts[@]} == 0 )); then
    release_die "no e2e test scripts found in $RELEASE_REPO_ROOT/scripts"
fi

release_require_command swift
release_require_command python3
release_note "Building debug binaries for E2E suite..."
(
    cd "$RELEASE_REPO_ROOT"
    release_enable_swift_local_caches
    swift build --disable-sandbox --product fyluro >/dev/null
    swift build --disable-sandbox --product fyluro-launcher >/dev/null
)
export FYLURO_SKIP_BUILD=1

log_dir="$RELEASE_REPO_ROOT/.tmp/e2e-logs"
rm -rf "$log_dir"
mkdir -p "$log_dir"

python3 - "$RELEASE_REPO_ROOT" "$jobs" "$quiet" "$skip_disk_images" "$log_dir" "${e2e_scripts[@]}" <<'PY'
from concurrent.futures import ThreadPoolExecutor, as_completed
import os
from pathlib import Path
import subprocess
import sys
import time

repo_root = Path(sys.argv[1])
jobs = int(sys.argv[2])
quiet = sys.argv[3] == "1"
skip_disk_images = sys.argv[4] == "1"
log_dir = Path(sys.argv[5])
scripts = [Path(p) for p in sys.argv[6:]]

DISK_IMAGE_SCRIPTS = {
    "e2e-eject-test.sh",
    "e2e-hostile-filenames-test.sh",
    "e2e-unicode-normalization-test.sh",
}
APP_E2E_SCRIPT = "app-e2e-launcher-test.sh"

cli_parallel = []
app_serial = []
disk_serial = []
skipped = []

for s in scripts:
    if s.name in DISK_IMAGE_SCRIPTS:
        if skip_disk_images:
            skipped.append(s.name)
        else:
            disk_serial.append(s)
    elif s.name == APP_E2E_SCRIPT:
        app_serial.append(s)
    else:
        cli_parallel.append(s)

def run_one(script: Path) -> tuple[str, int, float, str, Path]:
    start = time.monotonic()
    proc = subprocess.run(
        [str(script)],
        cwd=repo_root,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors="replace",
    )
    elapsed = time.monotonic() - start
    output = proc.stdout or ""
    log_path = log_dir / f"{script.name}.log"
    log_path.write_text(output, encoding="utf-8")
    return script.name, proc.returncode, elapsed, output, log_path

results = []
suite_start = time.monotonic()

def handle_result(res: tuple[str, int, float, str, Path]) -> None:
    name, rc, elapsed, output, log_path = res
    results.append((name, rc, elapsed, log_path))
    if quiet:
        if rc != 0:
            lines = output.splitlines()
            print(f"FAIL  {elapsed:6.2f}s  {name} (log: .tmp/e2e-logs/{log_path.name})", file=sys.stderr)
            for line in lines[-60:]:
                print(f"  {line}", file=sys.stderr)
    else:
        print(f"--- {name} ({elapsed:.2f}s, exit={rc}) ---", flush=True)
        if output:
            print(output, end="" if output.endswith("\n") else "\n", flush=True)

if cli_parallel:
    print(f"Running {len(cli_parallel)} CLI E2E scripts (jobs={jobs})...", file=sys.stderr, flush=True)
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        futures = [pool.submit(run_one, s) for s in cli_parallel]
        for fut in as_completed(futures):
            handle_result(fut.result())

for s in app_serial:
    print(f"Running {s.name}...", file=sys.stderr, flush=True)
    handle_result(run_one(s))

for s in disk_serial:
    print(f"Running {s.name}...", file=sys.stderr, flush=True)
    handle_result(run_one(s))

total_elapsed = time.monotonic() - suite_start
passed = [(n, t) for n, rc, t, _ in results if rc == 0]
failed = [(n, t) for n, rc, t, _ in results if rc != 0]

print()
print(f"E2E test summary (total wall: {total_elapsed:.2f}s):")
for name, elapsed in sorted(passed):
    print(f"  PASS  {elapsed:6.2f}s  {name}")
for name in sorted(skipped):
    print(f"  SKIP       -   {name} (requires hdiutil)")
for name, elapsed in sorted(failed):
    print(f"  FAIL  {elapsed:6.2f}s  {name}")

sys.exit(1 if failed else 0)
PY
