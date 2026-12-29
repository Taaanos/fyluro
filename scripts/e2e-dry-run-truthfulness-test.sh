#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/e2e-common.sh"

function usage() {
    cat <<'EOF'
Run dry-run truthfulness E2E checks (E2E-023).

Usage:
  scripts/e2e-dry-run-truthfulness-test.sh
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

e2e_run_python_suite "e2e-dry-run-truthfulness.py" "dry-run truthfulness E2E"
