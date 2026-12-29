#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/e2e-common.sh"

function usage() {
    cat <<'EOF'
Run crash/restart recovery E2E checks for retained staging + deterministic rerun behavior (E2E-022).

Usage:
  scripts/e2e-crash-restart-recovery-test.sh
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

e2e_run_python_suite "e2e-crash-restart-recovery.py" "crash/restart E2E"
