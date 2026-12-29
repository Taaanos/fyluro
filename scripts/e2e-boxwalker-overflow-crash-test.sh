#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/e2e-common.sh"

function usage() {
    cat <<'EOF'
Regression check for the fixed ISOBMFFBoxWalker integer-overflow crash (RT-P0-12 / E2E-040).
Confirms a crafted box header no longer crashes the real fyluro binary -- it's now handled
gracefully as an ordinary candidate with no resolvable embedded metadata, ingested normally.

Usage:
  scripts/e2e-boxwalker-overflow-crash-test.sh
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

e2e_run_python_suite "e2e-boxwalker-overflow-crash.py" "box-walker overflow-crash E2E"
