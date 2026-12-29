#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/e2e-common.sh"

function usage() {
    cat <<'EOF'
Run E2E checks for:
  - timestamp preservation on committed files (E2E-020)
  - destination-constrained writes audit (E2E-024)

Usage:
  scripts/e2e-timestamp-and-write-audit-test.sh
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

e2e_run_python_suite "e2e-timestamp-and-write-audit.py" "timestamp/write-audit E2E"
