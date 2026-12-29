#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/e2e-common.sh"

function usage() {
    cat <<'EOF'
Run existing-HDD ingest e2e checks against the bundled SD card fixtures.

Usage:
  scripts/existing-hdd-e2e-test.sh

Environment overrides:
  FYLURO_E2E_FIXTURE_PROFILE=fast|full   (default: fast)
  FYLURO_E2E_WORKERS=<n>                 (default: 4)
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

fixture_profile="${FYLURO_E2E_FIXTURE_PROFILE:-fast}"
workers="${FYLURO_E2E_WORKERS:-4}"

e2e_run_python_suite "existing-hdd-e2e.py" "existing-HDD e2e checks" \
    --fixture-profile "$fixture_profile" \
    --workers "$workers"
