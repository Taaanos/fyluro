#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/e2e-common.sh"

function usage() {
    cat <<'EOF'
Run deterministic unreadable-source-file E2E check (RT-P1-02).

Usage:
  scripts/e2e-unreadable-source-test.sh

Verifies that a single unreadable media file on the source card is recorded
as an explicit scan ERROR, that every other readable file on the card still
ingests deterministically, and that the run still completes VERIFIED with an
accurate error count rather than aborting or silently omitting the file.
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

release_require_command swift
release_require_command jq
release_require_command shasum
release_enable_swift_local_caches

binary="$RELEASE_REPO_ROOT/.build/debug/fyluro"
release_ensure_debug_fyluro_binary "unreadable-source E2E"

fixture_card="$RELEASE_REPO_ROOT/Tests/TestingDirs/SD_CARD1"
[[ -d "$fixture_card" ]] || release_die "missing source fixture: $fixture_card (run scripts/build-e2e-fixtures.py)"

temp_root="$(mktemp -d "${TMPDIR:-/tmp}/fyluro-e2e-unreadable.XXXXXX")"
source_path="$temp_root/source"
dest_path="$temp_root/dest"

function cleanup() {
    # chmod the planted file back so rm -rf can remove it under any umask.
    chmod u+rw "$source_path/DCIM/IMG_0083.DNG" 2>/dev/null || true
    rm -rf "$temp_root"
}
trap cleanup EXIT

mkdir -p "$source_path" "$dest_path"

cp -R "$fixture_card"/. "$source_path"

unreadable_file="$source_path/DCIM/IMG_0083.DNG"
[[ -f "$unreadable_file" ]] || release_die "expected fixture file missing: $unreadable_file"
unreadable_sha_before="$(shasum -a 256 "$unreadable_file" | awk '{print $1}')"
chmod 000 "$unreadable_file"

real_media_count="$(find "$source_path" -type f ! -name '.DS_Store' | wc -l | tr -d ' ')"
[[ "$real_media_count" -gt 1 ]] || release_die "expected multiple real media files in the cloned card"
readable_media_count=$((real_media_count - 1))

source_hashes_expected="$(cd "$source_path" && find . -type f ! -name '.DS_Store' ! -path './DCIM/IMG_0083.DNG' -print0 | xargs -0 shasum -a 256 | awk '{print $1}' | sort)"

source_state_before="$temp_root/source-state-before.tsv"
source_state_after="$temp_root/source-state-after.tsv"
e2e_write_tree_manifest "$source_path" "$source_state_before" "DCIM/IMG_0083.DNG"

release_note "Running ingest with one unreadable file planted in the source..."
set +e
output="$("$binary" --source "$source_path" --dest "$dest_path" --json)"
command_exit=$?
set -e

[[ "$command_exit" == "0" ]] || release_die "a single unreadable file must not abort import (exit was $command_exit)"

final_json="$(e2e_extract_final_json "$output")"

[[ "$(print -r -- "$final_json" | jq -r '.status_label')" == "VERIFIED" ]] || release_die "expected status_label=VERIFIED"
[[ "$(print -r -- "$final_json" | jq -r '.counts.errors')" == "1" ]] || release_die "expected errors=1 for the unreadable file"

candidates="$(print -r -- "$final_json" | jq -r '.counts.candidates')"
committed="$(print -r -- "$final_json" | jq -r '.counts.committed')"
[[ "$candidates" == "$readable_media_count" ]] || release_die "unreadable file must not be counted as a candidate (candidates=$candidates, expected=$readable_media_count)"
[[ "$committed" == "$readable_media_count" ]] || release_die "all readable media must still commit (committed=$committed, expected=$readable_media_count)"

receipt_path="$(print -r -- "$final_json" | jq -r '.receipt.path // empty')"
[[ -n "$receipt_path" && -f "$receipt_path" ]] || release_die "missing receipt path in final summary"

# One jq program per receipt keeps each check tied to the exact event it names.
jq -e -s --argjson expected "$readable_media_count" '
    any(.[]; .event_type == "ERROR" and .phase == "scan" and ((.data.path // "") | endswith("IMG_0083.DNG")))
    and any(.[]; .event_type == "SCAN_SUMMARY" and .phase == "scan" and .data.error_count == 1 and .data.candidate_count == $expected)
    and (([.[] | select(.event_type == "SUMMARY")] | last) as $s
         | $s != null and $s.data.verified_ok == true
           and $s.data.totals_by_outcome.committed == $expected
           and $s.data.totals_by_outcome.errors == 1)
' "$receipt_path" >/dev/null || release_die "receipt lacks the scan ERROR for IMG_0083.DNG, a SCAN_SUMMARY with error_count=1, or a matching SUMMARY"

# Committed files on disk must be exactly the readable source files.
disk_count="$(e2e_count_library_files "$dest_path")"
[[ "$disk_count" == "$readable_media_count" ]] || release_die "expected $readable_media_count committed files on disk, found $disk_count"
if find "$dest_path" -name 'IMG_0083.DNG' | grep -q .; then
    release_die "unreadable file leaked into the destination library"
fi
disk_hashes="$(e2e_library_file_hashes "$dest_path")"
[[ "$disk_hashes" == "$source_hashes_expected" ]] || release_die "committed file hashes differ from the readable source file hashes"

# I-1: the whole source card is unchanged, and the unreadable file keeps its stat.
e2e_write_tree_manifest "$source_path" "$source_state_after" "DCIM/IMG_0083.DNG"
diff -u "$source_state_before" "$source_state_after" >/dev/null || release_die "source card changed during ingest (I-1)"
[[ -f "$unreadable_file" ]] || release_die "unreadable source file was removed"
current_perms="$(stat -f '%Lp' "$unreadable_file")"
[[ "$current_perms" == "0" ]] || release_die "unreadable source file permissions were modified (now $current_perms)"
chmod u+r "$unreadable_file"
[[ "$(shasum -a 256 "$unreadable_file" | awk '{print $1}')" == "$unreadable_sha_before" ]] || release_die "unreadable source file content changed"

release_note "Deterministic unreadable-source-file E2E check passed."
