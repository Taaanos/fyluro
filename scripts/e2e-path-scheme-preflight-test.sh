#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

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

release_require_command python3
release_require_command swift
release_enable_swift_local_caches

binary="$RELEASE_REPO_ROOT/.build/debug/fyluro"
release_ensure_debug_fyluro_binary "path-scheme preflight E2E"

python3 "$RELEASE_SCRIPT_DIR/e2e-path-scheme-preflight.py" \
    --binary "$binary" \
    --repo-root "$RELEASE_REPO_ROOT"
