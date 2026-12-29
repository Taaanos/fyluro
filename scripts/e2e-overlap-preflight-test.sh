#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/e2e-common.sh"

function usage() {
    cat <<'EOF'
Run overlap preflight E2E checks for:
  - E2E-013 reject source == destination
  - E2E-014 reject destination nested in source

Usage:
  scripts/e2e-overlap-preflight-test.sh
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

e2e_run_python_suite "e2e-overlap-preflight.py" "overlap preflight E2E"
