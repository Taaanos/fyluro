#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

function usage() {
    cat <<'EOF'
Run deterministic verify-failure E2E check.

Usage:
  scripts/e2e-verify-failure-test.sh
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

release_require_command swift
release_require_command jq
release_enable_swift_local_caches

binary="$RELEASE_REPO_ROOT/.build/debug/fyluro"
release_ensure_debug_fyluro_binary "verify-failure E2E"

source_fixtures=(
    "$RELEASE_REPO_ROOT/Tests/TestingDirs/SD_CARD1/DCIM/IMG_8236.HEIC"
    "$RELEASE_REPO_ROOT/Tests/TestingDirs/SD_CARD1/DCIM/IMG_0187.HEIC"
)
for fixture in $source_fixtures; do
    [[ -f "$fixture" ]] || release_die "missing source fixture: $fixture"
done

temp_root="$(mktemp -d "${TMPDIR:-/tmp}/fyluro-e2e-verify-fail.XXXXXX")"
source_path="$temp_root/source"
dest_path="$temp_root/dest"

function cleanup() {
    rm -rf "$temp_root"
}

trap cleanup EXIT

mkdir -p "$source_path/DCIM" "$dest_path"
# Two files prove that a verify failure halts the commit of the remaining file.
cp $source_fixtures "$source_path/DCIM/"

release_note "Running verify-failure ingest with deterministic corruption hook..."
set +e
output="$(FYLURO_TEST_CORRUPT_STAGING_BEFORE_VERIFY=1 "$binary" --source "$source_path" --dest "$dest_path" --json --max-parallel-copies 1)"
command_exit=$?
set -e

[[ "$command_exit" == "2" ]] || release_die "expected exit code 2 for verify failure scenario, got $command_exit"

final_json="$(print -r -- "$output" | jq -s '.[-1]')"

[[ "$(print -r -- "$final_json" | jq -r '.status')" == "aborted" ]] || release_die "expected status=aborted"
[[ "$(print -r -- "$final_json" | jq -r '.status_label')" == "FAILED" ]] || release_die "expected status_label=FAILED"
[[ "$(print -r -- "$final_json" | jq -r '.failure.phase')" == "verify" ]] || release_die "expected failure.phase=verify"
[[ "$(print -r -- "$final_json" | jq -r '.counts.candidates')" == "2" ]] || release_die "expected 2 candidates"
[[ "$(print -r -- "$final_json" | jq -r '.counts.committed')" == "0" ]] || release_die "expected committed=0 on verify failure"

receipt_path="$(print -r -- "$final_json" | jq -r '.receipt.path // empty')"
[[ -n "$receipt_path" ]] || release_die "missing receipt path in final summary"
[[ -f "$receipt_path" ]] || release_die "receipt file not found: $receipt_path"

jq -e -s '
    any(.[]; .event_type == "FILE_VERIFY_STARTED")
    and any(.[]; .event_type == "FILE_VERIFIED" and .data.hash_match == false and .data.outcome == "failed"
                 and (.data.hash_sha256_source != .data.hash_sha256_staging))
    and any(.[]; .event_type == "ERROR" and .phase == "verify")
    and ([.[] | select(.event_type == "FILE_COMMIT_STARTED" or .event_type == "FILE_COMMITTED")] | length) == 0
    and (([.[] | select(.event_type == "SUMMARY")] | last) as $s | $s != null and $s.data.verified_ok == false)
' "$receipt_path" >/dev/null || release_die "receipt is not valid NDJSON with a failed FILE_VERIFIED (hash_match=false), a verify ERROR, no commit events and SUMMARY.verified_ok=false"

library_count="$(find "$dest_path" -type f ! -path "$dest_path/_ingest_receipts/*" ! -path "$dest_path/_ingest_staging/*" | wc -l | tr -d ' ')"
[[ "$library_count" == "0" ]] || release_die "expected zero committed library files after verify failure, found $library_count"

staging_path="$(print -r -- "$final_json" | jq -r '.staging_session_path // empty')"
[[ -n "$staging_path" ]] || release_die "missing staging_session_path in final summary"
[[ -d "$staging_path" ]] || release_die "staging session path should be retained on verify failure: $staging_path"
staged_count="$(find "$staging_path" -type f | wc -l | tr -d ' ')"
[[ "$staged_count" -ge 2 ]] || release_die "expected both files retained in staging, found $staged_count"

release_note "Deterministic verify-failure E2E check passed."
