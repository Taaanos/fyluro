#!/bin/zsh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BASELINE_FILE="$SCRIPT_DIR/architecture-baseline.txt"

function usage() {
    cat <<'EOF'
Check architecture rules with a ratchet baseline (ADR-009).

Usage:
  scripts/check-architecture.sh            Compare counts with the baseline.
  scripts/check-architecture.sh --update   Lower the baseline to the current counts.
  scripts/check-architecture.sh -h         Show this help.

Each metric counts one type of known violation in Sources/.
A count can go down, but it must not go up.
When you remove a violation, run --update and commit the new baseline
in the same commit. --update refuses to raise any count.

Metrics:
  core_sdk_import_files  FyluroCore files that import an I/O or UI SDK
                         (AVFoundation, ImageIO, AppKit, SwiftUI, CoreMedia,
                         IOKit, UniformTypeIdentifiers).
  core_io_files          FyluroCore files that use FileManager, FileHandle,
                         Process, URLSession, fopen, or open().
  bool_state_flags       `var isX: Bool` declarations in Sources/.
  force_try_cast         `try!` and `as!` uses in Sources/.
EOF
}

mode="check"
case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    --update) mode="update" ;;
    "") ;;
    *) print -u2 "error: unknown argument: $1"; usage >&2; exit 2 ;;
esac

cd "$REPO_ROOT/Sources"

# grep exits 1 when nothing matches; `|| true` keeps a zero count valid under `set -e`.
function count_files() {
    local pattern="$1"; shift
    { grep -lE "$pattern" "$@" 2>/dev/null || true; } | wc -l | tr -d ' '
}

function count_lines() {
    local pattern="$1"; shift
    { grep -rhE "$pattern" "$@" 2>/dev/null || true; } | wc -l | tr -d ' '
}

typeset -A current
current[core_sdk_import_files]=$(count_files \
    '^(@preconcurrency )?import (AVFoundation|ImageIO|AppKit|SwiftUI|CoreMedia|IOKit|UniformTypeIdentifiers)' \
    FyluroCore/*.swift)
current[core_io_files]=$(count_files \
    '\b(FileManager|FileHandle|Process\(|URLSession|fopen|open\()' \
    FyluroCore/*.swift)
current[bool_state_flags]=$(count_lines 'var is[A-Z][A-Za-z0-9]*: Bool' .)
current[force_try_cast]=$(count_lines 'try!|as! ' .)

metrics=(core_sdk_import_files core_io_files bool_state_flags force_try_cast)

if [[ ! -f "$BASELINE_FILE" ]]; then
    print -u2 "error: baseline not found: $BASELINE_FILE"
    exit 2
fi

typeset -A baseline
while IFS='=' read -r key value; do
    [[ -z "$key" || "$key" == \#* ]] && continue
    baseline[$key]="$value"
done < "$BASELINE_FILE"

failed=0
lowered=0
for metric in $metrics; do
    base="${baseline[$metric]:-}"
    now="${current[$metric]}"
    if [[ -z "$base" ]]; then
        print -u2 "error: metric missing from baseline: $metric"
        failed=1
        continue
    fi
    if (( now > base )); then
        print "FAIL  $metric: $now (baseline $base)"
        failed=1
    elif (( now < base )); then
        print "LOWER $metric: $now (baseline $base)"
        lowered=1
    else
        print "OK    $metric: $now"
    fi
done

if (( failed )); then
    print -u2 "\nArchitecture check failed. Remove the new violations (see AGENTS.md, ADR-009)."
    exit 1
fi

if [[ "$mode" == "update" ]]; then
    {
        print "# Ratchet baseline for scripts/check-architecture.sh (ADR-009)."
        print "# Counts can go down. They must not go up."
        print "# Update with: scripts/check-architecture.sh --update"
        for metric in $metrics; do
            print "$metric=${current[$metric]}"
        done
    } > "$BASELINE_FILE"
    print "\nBaseline updated: $BASELINE_FILE"
elif (( lowered )); then
    print "\nCounts went down. Run scripts/check-architecture.sh --update and commit the new baseline."
fi
