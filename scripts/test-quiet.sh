#!/bin/zsh

set -euo pipefail
zmodload zsh/datetime

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

function usage() {
    cat <<'EOF'
Run Swift tests with tiered defaults and compact output.

Usage:
  scripts/test-quiet.sh [--tier t0|t1|t2] [--with-hig] [--changed] [--filter <regex>] [--skip <regex>] [--verbose]
  scripts/test-quiet.sh -h

Tiers:
  t0  Inner loop. Sets FYLURO_SIM_PROFILE=fast. Requires --filter or --changed.
  t1  Pre-commit (default). Sets FYLURO_SIM_PROFILE=fast and skips LauncherHIG
      unless --with-hig is set.
  t2  Pre-push full suite. Runs all simulation seeds and LauncherHIG tests.

Options:
  --tier <t0|t1|t2>   Select test tier (default: t1).
  --with-hig          Include LauncherHIG tests in t1.
  --changed           Scope tests to files changed in git working tree.
  --filter <regex>    Pass --filter <regex> to swift test.
  --skip <regex>      Pass --skip <regex> to swift test.
  --verbose           Print full unfiltered swift test output.
  -h, --help          Show this help.

Full raw output is always saved to .tmp/last-test.log.
EOF
}

tier="t1"
with_hig=0
changed_mode=0
verbose=0
typeset -a filters skips
filters=()
skips=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --tier)
            shift
            [[ $# -gt 0 ]] || release_die "--tier requires a value (t0, t1, or t2)"
            tier="$1"
            ;;
        --with-hig)
            with_hig=1
            ;;
        --changed)
            changed_mode=1
            ;;
        --filter)
            shift
            [[ $# -gt 0 ]] || release_die "--filter requires a regex"
            filters+=("$1")
            ;;
        --skip)
            shift
            [[ $# -gt 0 ]] || release_die "--skip requires a regex"
            skips+=("$1")
            ;;
        --verbose)
            verbose=1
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

case "$tier" in
    t0|t1|t2) ;;
    *) release_die "unsupported tier: $tier (expected t0, t1, or t2)" ;;
esac

if [[ "$tier" == "t0" && "$changed_mode" -eq 0 && ${#filters[@]} -eq 0 ]]; then
    release_die "--tier t0 requires --filter <regex> or --changed"
fi

release_require_command swift
release_require_command python3
release_enable_swift_local_caches

mode_label="$tier"
if (( changed_mode )); then
    mode_label="changed"
    typeset -a changed_files
    changed_files=()
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        file_path="${line[4,-1]}"
        if [[ "$file_path" == *" -> "* ]]; then
            file_path="${file_path##* -> }"
        fi
        changed_files+=("$file_path")
    done < <(git -C "$RELEASE_REPO_ROOT" status --porcelain)

    has_core=0
    has_engine=0
    has_launcher=0
    has_cli_or_pkg=0
    has_relevant=0

    for f in $changed_files; do
        case "$f" in
            Sources/FyluroCore/*|Tests/fyluroTests/*)
                has_core=1
                has_relevant=1
                ;;
            Sources/FyluroEngine/*|Tests/FyluroEngineTests/*)
                has_engine=1
                has_relevant=1
                ;;
            Sources/fyluroLauncher/*|Tests/fyluroLauncherTests/*)
                has_launcher=1
                has_relevant=1
                ;;
            Sources/fyluro/*|Package.swift|Package.resolved)
                has_cli_or_pkg=1
                has_relevant=1
                ;;
        esac
    done

    if (( ! has_relevant )); then
        print -- "PASS [changed] no Swift source or test changes; skipped."
        exit 0
    fi

    export FYLURO_SIM_PROFILE=fast
    if (( has_cli_or_pkg )); then
        if (( ! has_launcher && ! with_hig )); then
            skips+=("LauncherHIG")
        fi
    elif (( has_core && ! has_engine && ! has_launcher )); then
        filters+=("fyluroTests")
    elif (( has_engine && ! has_launcher )); then
        filters+=("fyluroTests|FyluroEngineTests")
    elif (( has_launcher && ! has_core && ! has_engine )); then
        filters+=("fyluroLauncherTests")
    else
        # Cross-layer change across core/engine/launcher.
        if (( ! has_launcher && ! with_hig )); then
            skips+=("LauncherHIG")
        fi
    fi
elif [[ "$tier" == "t0" ]]; then
    export FYLURO_SIM_PROFILE=fast
elif [[ "$tier" == "t1" ]]; then
    export FYLURO_SIM_PROFILE=fast
    if (( ! with_hig )); then
        skips+=("LauncherHIG")
    fi
else
    # t2 runs the full simulation suite and LauncherHIG tests.
    unset FYLURO_SIM_PROFILE
fi

typeset -a cmd
cmd=(swift test --disable-sandbox)
for f in $filters; do
    cmd+=(--filter "$f")
done
for s in $skips; do
    cmd+=(--skip "$s")
done

log_file="$RELEASE_REPO_ROOT/.tmp/last-test.log"
mkdir -p "$(dirname "$log_file")"

start_time="$EPOCHREALTIME"
set +e
if (( verbose )); then
    (cd "$RELEASE_REPO_ROOT" && "${cmd[@]}") 2>&1 | tee "$log_file"
    rc=$pipestatus[1]
else
    (cd "$RELEASE_REPO_ROOT" && "${cmd[@]}") >"$log_file" 2>&1
    rc=$?
fi
set -e
end_time="$EPOCHREALTIME"

if (( verbose )); then
    exit "$rc"
fi

python3 - "$log_file" "$rc" "$mode_label" "$start_time" "$end_time" <<'PY'
import re
import sys
from pathlib import Path

log_path = Path(sys.argv[1])
rc = int(sys.argv[2])
mode = sys.argv[3]
elapsed = float(sys.argv[5]) - float(sys.argv[4])

text = log_path.read_text(encoding="utf-8", errors="replace")
raw_kb = len(text.encode("utf-8")) / 1024.0
cases = re.findall(r"Test Case '-\[([^\]]+)\]' (passed|failed|skipped)", text)
total = len(cases)
failed = sum(1 for _, status in cases if status == "failed")
skipped = sum(1 for _, status in cases if status == "skipped")

if rc == 0:
    print(f"PASS [{mode}] {total} tests ({failed} failed, {skipped} skipped) in {elapsed:.2f}s | raw log: {raw_kb:.1f} KB suppressed (.tmp/last-test.log)")
    sys.exit(0)

print(f"FAIL [{mode}] exit={rc} in {elapsed:.2f}s | full log: .tmp/last-test.log")
lines = text.splitlines()
interesting = [
    line for line in lines
    if (
        "error:" in line
        or "failed (" in line
        or "Assertion Failure" in line
        or "XCTAssert" in line
    )
]
if not interesting:
    interesting = lines[-40:]
for line in interesting[:60]:
    print(line)
if len(interesting) > 60:
    print(f"... ({len(interesting) - 60} more lines truncated; inspect .tmp/last-test.log)")
sys.exit(rc)
PY
