#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/e2e-common.sh"

function usage() {
    cat <<'EOF'
Run CLI signal cancellation E2E checks (SIGINT, SIGTERM, SIGHUP, and double-signal force exit).

Usage:
  scripts/e2e-cli-signal-cancellation-test.sh
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

e2e_run_python_suite "e2e-cli-signal-cancellation.py" "CLI signal cancellation E2E"
