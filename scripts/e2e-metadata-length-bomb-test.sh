#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/e2e-common.sh"

function usage() {
    cat <<'EOF'
Regression check for the fixed unbounded embedded-metadata-string issue (RT-P1-10 / E2E-041).
Confirms an oversized "Model:" field in a crafted video no longer (a) blocks ingestion of the
entire card, or (b) produces an absurd-but-legal camera folder -- both variants now fall back
to unknown-camera safely, via the real fyluro binary with --pdf enabled.

Usage:
  scripts/e2e-metadata-length-bomb-test.sh
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

e2e_run_python_suite "e2e-metadata-length-bomb.py" "metadata length-bomb E2E"
