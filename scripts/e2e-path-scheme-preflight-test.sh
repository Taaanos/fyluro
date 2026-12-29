#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/e2e-common.sh"

function usage() {
    cat <<'EOF'
Run CLI path-scheme preflight E2E checks (ST-24, ROL-6 Section 11, ADR-010):
  - --help exposes path scheme and override flags
  - mismatched real run rejects with exit 1 and zero writes
  - mismatched dry run warns, records mismatch fields, and keeps archive scheme unchanged
  - overridden real run records override fields and updates latest archive scheme
  - switching back reports earlier archive receipts and exact matching flags

Usage:
  scripts/e2e-path-scheme-preflight-test.sh
  scripts/e2e-path-scheme-preflight-test.sh -h
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

e2e_run_python_suite "e2e-path-scheme-preflight.py" "path-scheme preflight E2E"
