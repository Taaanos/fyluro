#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

function usage() {
    cat <<'EOF'
Run deterministic fault-injection E2E checks for:
  - destination disconnect during copy/commit
  - disk full during copy
  - insufficient destination space preflight (E2E-034)
  - receipt failover from destination to local temp

Usage:
  scripts/e2e-fault-injection-test.sh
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
release_ensure_debug_fyluro_binary "fault-injection E2E"

source_fixture="$RELEASE_REPO_ROOT/Tests/TestingDirs/SD_CARD1"
[[ -d "$source_fixture" ]] || release_die "missing source fixture: $source_fixture"

temp_root="$(mktemp -d "${TMPDIR:-/tmp}/fyluro-e2e-fault-injection.XXXXXX")"
fallback_list="$temp_root/.fallback_receipts"
: > "$fallback_list"

function cleanup() {
    local fallback_file
    # The local fallback receipt lives outside temp_root, so remove it explicitly.
    while IFS= read -r fallback_file; do
        [[ -n "$fallback_file" ]] && rm -f "$fallback_file"
    done < "$fallback_list"
    rm -rf "$temp_root"
}
trap cleanup EXIT

function extract_final_json() {
    local output="$1"
    print -r -- "$output" | jq -s '.[-1]'
}

function count_library_files() {
    local dest="$1"
    find "$dest" -type f ! -path "$dest/_ingest_receipts/*" ! -path "$dest/_ingest_staging/*" | wc -l | tr -d ' '
}

function assert_failure_result() {
    local label="$1"
    local final_json="$2"
    local expected_phase="$3"
    local dest="$4"
    local expect_staged_files="$5"

    [[ "$(print -r -- "$final_json" | jq -r '.status')" == "aborted" ]] || release_die "${label}: expected status=aborted"
    [[ "$(print -r -- "$final_json" | jq -r '.status_label')" == "FAILED" ]] || release_die "${label}: expected status_label=FAILED"
    [[ "$(print -r -- "$final_json" | jq -r '.failure.phase')" == "$expected_phase" ]] || release_die "${label}: expected failure.phase=$expected_phase"
    [[ "$(print -r -- "$final_json" | jq -r '.counts.committed')" == "0" ]] || release_die "${label}: expected counts.committed=0"
    [[ "$(count_library_files "$dest")" == "0" ]] || release_die "${label}: library files exist on disk after a failed run"

    local receipt_path
    receipt_path="$(print -r -- "$final_json" | jq -r '.receipt.path // empty')"
    [[ -n "$receipt_path" ]] || release_die "${label}: missing receipt path"
    [[ -f "$receipt_path" ]] || release_die "${label}: receipt file missing at $receipt_path"
    jq -e -s --arg phase "$expected_phase" '
        any(.[]; .event_type == "SESSION_STARTED")
        and any(.[]; .event_type == "ERROR" and .phase == $phase)
        and any(.[]; .event_type == "SESSION_FINISHED")
        and (([.[] | select(.event_type == "SUMMARY")] | last) as $s | $s != null and $s.data.verified_ok == false)
    ' "$receipt_path" >/dev/null || release_die "${label}: receipt is not valid NDJSON with SESSION_STARTED, ERROR(${expected_phase}), SUMMARY.verified_ok=false, SESSION_FINISHED"

    local staging_path staged_count
    staging_path="$(print -r -- "$final_json" | jq -r '.staging_session_path // empty')"
    [[ -n "$staging_path" ]] || release_die "${label}: missing staging_session_path"
    if [[ "$expect_staged_files" == "1" ]]; then
        [[ -d "$staging_path" ]] || release_die "${label}: staging path should be retained on failure"
        staged_count="$(find "$staging_path" -type f | wc -l | tr -d ' ')"
        [[ "$staged_count" -ge 1 ]] || release_die "${label}: expected staged files inside $staging_path"
    else
        [[ "$(print -r -- "$final_json" | jq -r '.counts.copied')" == "0" ]] || release_die "${label}: expected counts.copied=0"
        if [[ -d "$dest/_ingest_staging" ]]; then
            [[ "$(find "$dest/_ingest_staging" -type f | wc -l | tr -d ' ')" == "0" ]] || release_die "${label}: staged files exist although no copy started"
        fi
    fi
}

function run_copy_disconnect_failure() {
    local dest="$temp_root/dest-copy-disconnect"
    mkdir -p "$dest"

    release_note "Running E2E-015 copy-phase disconnect failure simulation..."
    local output=""
    local command_exit=0
    set +e
    output="$(
        FYLURO_TEST_FAIL_COPY_ON_NTH_FILE=2 \
        FYLURO_TEST_FAIL_COPY_ERROR_MESSAGE="Simulated destination disconnect during copy" \
        "$binary" --source "$source_fixture" --dest "$dest" --json --max-parallel-copies 1
    )"
    command_exit=$?
    set -e
    [[ "$command_exit" == "5" ]] || release_die "E2E-015 copy disconnect: expected exit 5, got $command_exit"

    local final_json
    final_json="$(extract_final_json "$output")"
    assert_failure_result "E2E-015 copy disconnect" "$final_json" "copy" "$dest" 1
}

function run_commit_disconnect_failure() {
    local dest="$temp_root/dest-commit-disconnect"
    mkdir -p "$dest"

    release_note "Running E2E-015 commit-phase disconnect failure simulation..."
    local output=""
    local command_exit=0
    set +e
    output="$(
        FYLURO_TEST_FAIL_COMMIT_ON_NTH_FILE=1 \
        FYLURO_TEST_FAIL_COMMIT_ERROR_MESSAGE="Simulated destination disconnect during commit" \
        "$binary" --source "$source_fixture" --dest "$dest" --json --max-parallel-copies 1
    )"
    command_exit=$?
    set -e
    [[ "$command_exit" == "6" ]] || release_die "E2E-015 commit disconnect: expected exit 6, got $command_exit"

    local final_json
    final_json="$(extract_final_json "$output")"
    assert_failure_result "E2E-015 commit disconnect" "$final_json" "commit" "$dest" 1

    local receipt_path
    receipt_path="$(print -r -- "$final_json" | jq -r '.receipt.path // empty')"
    jq -e -s 'any(.[]; .event_type == "FILE_COMMIT_STARTED")' "$receipt_path" >/dev/null || release_die "E2E-015 commit disconnect: missing FILE_COMMIT_STARTED"
}

function run_disk_full_failure() {
    local dest="$temp_root/dest-disk-full"
    mkdir -p "$dest"

    release_note "Running E2E-016 disk-full failure simulation..."
    local output=""
    local command_exit=0
    set +e
    output="$(
        FYLURO_TEST_FAIL_COPY_ON_NTH_FILE=2 \
        FYLURO_TEST_FAIL_COPY_ERROR_MESSAGE="No space left on device (simulated ENOSPC)" \
        "$binary" --source "$source_fixture" --dest "$dest" --json --max-parallel-copies 1
    )"
    command_exit=$?
    set -e
    [[ "$command_exit" == "5" ]] || release_die "E2E-016 disk full: expected exit 5, got $command_exit"

    local final_json
    final_json="$(extract_final_json "$output")"
    assert_failure_result "E2E-016 disk full" "$final_json" "copy" "$dest" 1
    print -r -- "$final_json" | jq -e '.failure.reason | contains("No space left on device")' >/dev/null || release_die "E2E-016 disk full: failure reason missing ENOSPC signal"
}

function run_insufficient_disk_space_preflight() {
    local dest="$temp_root/dest-insufficient-space"
    mkdir -p "$dest"

    release_note "Running E2E-034 insufficient-disk-space preflight simulation..."
    local output=""
    local command_exit=0
    set +e
    output="$(
        FYLURO_TEST_FORCE_INSUFFICIENT_DISK_SPACE=1 \
        "$binary" --source "$source_fixture" --dest "$dest" --json --max-parallel-copies 1
    )"
    command_exit=$?
    set -e
    [[ "$command_exit" == "5" ]] || release_die "E2E-034 insufficient space: expected exit 5, got $command_exit"

    local final_json
    final_json="$(extract_final_json "$output")"
    # The check runs before any copy starts, so nothing is staged.
    assert_failure_result "E2E-034 insufficient space" "$final_json" "copy" "$dest" 0
    print -r -- "$final_json" | jq -e '.failure.reason | contains("Destination has insufficient free space")' >/dev/null || release_die "E2E-034 insufficient space: failure reason missing space message"
}

function run_receipt_failover() {
    local dest="$temp_root/dest-receipt-failover"
    mkdir -p "$dest"

    release_note "Running E2E-017 receipt failover simulation..."
    local output=""
    if ! output="$(
        FYLURO_TEST_RECEIPT_FAIL_DEST_APPEND_AT_EVENT_INDEX=3 \
        "$binary" --source "$source_fixture" --dest "$dest" --json --max-parallel-copies 1
    )"; then
        release_die "E2E-017 receipt failover command failed unexpectedly"
    fi

    local final_json
    final_json="$(extract_final_json "$output")"
    [[ "$(print -r -- "$final_json" | jq -r '.status')" == "completed" ]] || release_die "E2E-017 receipt failover: expected status=completed"
    [[ "$(print -r -- "$final_json" | jq -r '.status_label')" == "VERIFIED" ]] || release_die "E2E-017 receipt failover: expected status_label=VERIFIED"
    [[ "$(print -r -- "$final_json" | jq -r '.receipt.sink')" == "localFallback" ]] || release_die "E2E-017 receipt failover: expected final receipt sink localFallback"
    [[ "$(print -r -- "$final_json" | jq -r '.counts.committed')" == "11" ]] || release_die "E2E-017 receipt failover: expected 11 committed files"
    [[ "$(count_library_files "$dest")" == "11" ]] || release_die "E2E-017 receipt failover: expected 11 library files on disk"

    local fallback_receipt_path
    fallback_receipt_path="$(print -r -- "$final_json" | jq -r '.receipt.path // empty')"
    [[ -n "$fallback_receipt_path" ]] || release_die "E2E-017 receipt failover: missing fallback receipt path"
    print -r -- "$fallback_receipt_path" >> "$fallback_list"
    [[ -f "$fallback_receipt_path" ]] || release_die "E2E-017 receipt failover: fallback receipt missing at $fallback_receipt_path"

    local summary_event
    summary_event="$(jq -s 'map(select(.event_type=="SUMMARY")) | last' "$fallback_receipt_path")"
    [[ "$summary_event" != "null" ]] || release_die "E2E-017 receipt failover: missing SUMMARY event in fallback receipt"

    local transition_count receipt_paths_count destination_receipt_path
    transition_count="$(print -r -- "$summary_event" | jq -r '.data.receipt_sink_transitions | length')"
    receipt_paths_count="$(print -r -- "$summary_event" | jq -r '.data.receipt_paths | length')"
    [[ "$transition_count" -ge 1 ]] || release_die "E2E-017 receipt failover: expected at least one sink transition"
    [[ "$receipt_paths_count" -ge 2 ]] || release_die "E2E-017 receipt failover: expected destination and fallback receipt paths"
    print -r -- "$summary_event" | jq -e '.data.receipt_sink_transitions[0].reason == "destination_receipt_append_failed"' >/dev/null || release_die "E2E-017 receipt failover: unexpected sink transition reason"

    destination_receipt_path="$(print -r -- "$summary_event" | jq -r '.data.receipt_paths[] | select(.kind=="destination") | .path' | head -n1)"
    [[ -n "$destination_receipt_path" ]] || release_die "E2E-017 receipt failover: missing destination receipt path in summary"
    [[ -f "$destination_receipt_path" ]] || release_die "E2E-017 receipt failover: destination receipt file missing at $destination_receipt_path"

    # Failover may replay unflushed lines, so the two files may overlap but must leave no gap.
    local dest_indices fallback_indices
    dest_indices="$(jq -c -s 'map(.event_index)' "$destination_receipt_path")"
    fallback_indices="$(jq -c -s 'map(.event_index)' "$fallback_receipt_path")"
    jq -n -e --argjson d "$dest_indices" --argjson f "$fallback_indices" '
        ($d | length) > 0 and ($f | length) > 0
        and $d == [range(1; ($d | length) + 1)]
        and $f == [range($f[0]; $f[0] + ($f | length))]
        and $f[0] <= ($d | last) + 1
        and ($f | last) > ($d | last)
        and (($d + $f) | unique) == [range(1; ($f | last) + 1)]
    ' >/dev/null || release_die "E2E-017 receipt failover: event_index sequence is not continuous across destination and fallback receipts (dest=$dest_indices fallback=$fallback_indices)"
}

run_copy_disconnect_failure
run_commit_disconnect_failure
run_disk_full_failure
run_insufficient_disk_space_preflight
run_receipt_failover

release_note "Deterministic fault-injection E2E checks passed."
