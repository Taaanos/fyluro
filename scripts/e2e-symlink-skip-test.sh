#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

function usage() {
    cat <<'EOF'
Run deterministic symlink skip-and-warn E2E check (RT-P1-07).

Usage:
  scripts/e2e-symlink-skip-test.sh

Verifies that symbolic links in the source are skipped (not imported) and
reported as warnings, that their out-of-bound targets are never followed
into the library, that a single stray symlink does not abort the import,
and that the source card is left unchanged.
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
release_ensure_debug_fyluro_binary "symlink skip E2E"

fixture_card="$RELEASE_REPO_ROOT/Tests/TestingDirs/SD_CARD1"
[[ -d "$fixture_card" ]] || release_die "missing source fixture: $fixture_card (run scripts/build-e2e-fixtures.py)"

temp_root="$(mktemp -d "${TMPDIR:-/tmp}/fyluro-e2e-symlink.XXXXXX")"
source_path="$temp_root/source"
external_root="$temp_root/external"
dest_path="$temp_root/dest"

function cleanup() {
    rm -rf "$temp_root"
}
trap cleanup EXIT

# Full state of a tree (I-1): directories, symlinks with their targets, and
# regular files with size, mtime and SHA-256.
function write_tree_state() {
    local root="$1"
    local output_path="$2"
    (
        cd "$root"
        find . -mindepth 1 -type d | sort
        find . -type l | sort | while IFS= read -r rel_path; do
            printf '%s\t->\t%s\n' "$rel_path" "$(readlink "$rel_path")"
        done
        find . -type f ! -name '.DS_Store' -print0 | sort -z | while IFS= read -r -d '' rel_path; do
            printf '%s\t%s\t%s\t%s\n' "$rel_path" "$(stat -f '%z' "$rel_path")" "$(stat -f '%m' "$rel_path")" "$(shasum -a 256 "$rel_path" | awk '{print $1}')"
        done
    ) > "$output_path"
}

mkdir -p "$source_path" "$external_root/outside-dir" "$dest_path"

cp -R "$fixture_card"/. "$source_path"

print -n "fyluro-e2e-symlink-target-photo" > "$external_root/secret.JPG"
print -n "fyluro-e2e-symlink-target-in-dir" > "$external_root/outside-dir/hidden.JPG"

ln -s "$external_root/secret.JPG" "$source_path/DCIM/escape.JPG"
ln -s "$external_root/outside-dir" "$source_path/DCIM/linkdir"

# Real media files only (find -type f does not follow or count symlinks).
real_media_count="$(find "$source_path" -type f ! -name '.DS_Store' | wc -l | tr -d ' ')"
[[ "$real_media_count" -gt 0 ]] || release_die "expected at least one real media file in the cloned card"
source_hashes_expected="$(cd "$source_path" && find . -type f ! -name '.DS_Store' -print0 | xargs -0 shasum -a 256 | awk '{print $1}' | sort)"

write_tree_state "$source_path" "$temp_root/source-before.tsv"
write_tree_state "$external_root" "$temp_root/external-before.tsv"

release_note "Running ingest with two boundary-escaping symlinks planted in the source..."
set +e
output="$("$binary" --source "$source_path" --dest "$dest_path" --json)"
command_exit=$?
set -e

[[ "$command_exit" == "0" ]] || release_die "a stray symlink must not abort import (exit was $command_exit)"

final_json="$(print -r -- "$output" | jq -s '.[-1]')"

[[ "$(print -r -- "$final_json" | jq -r '.status_label')" == "VERIFIED" ]] || release_die "expected status_label=VERIFIED"
[[ "$(print -r -- "$final_json" | jq -r '.counts.errors')" == "0" ]] || release_die "expected errors=0"

committed="$(print -r -- "$final_json" | jq -r '.counts.committed')"
candidates="$(print -r -- "$final_json" | jq -r '.counts.candidates')"
[[ "$candidates" == "$real_media_count" ]] || release_die "symlinks must not be counted as candidates (candidates=$candidates, real=$real_media_count)"
[[ "$committed" == "$real_media_count" ]] || release_die "all real media must commit; symlinks add nothing (committed=$committed, real=$real_media_count)"

receipt_path="$(print -r -- "$final_json" | jq -r '.receipt.path // empty')"
[[ -n "$receipt_path" && -f "$receipt_path" ]] || release_die "missing receipt path in final summary"

# Each check names the exact SCAN_WARNING/SCAN_SUMMARY/SUMMARY event it proves.
jq -e -s --argjson expected "$real_media_count" '
    ([.[] | select(.event_type == "SCAN_WARNING" and .phase == "scan" and .data.category == "symbolic_link_skipped")]) as $w
    | ($w | length) == 2
      and any($w[]; (.data.path // "") | endswith("escape.JPG"))
      and any($w[]; (.data.path // "") | endswith("linkdir"))
      and any(.[]; .event_type == "SCAN_SUMMARY" and .phase == "scan" and .data.warning_count == 2 and .data.error_count == 0 and .data.candidate_count == $expected)
      and (([.[] | select(.event_type == "SUMMARY")] | last) as $s
           | $s != null and $s.data.verified_ok == true
             and $s.data.totals_by_outcome.committed == $expected
             and $s.data.totals_by_outcome.errors == 0)
' "$receipt_path" >/dev/null || release_die "receipt lacks exactly 2 symbolic_link_skipped warnings (escape.JPG, linkdir), a matching SCAN_SUMMARY, or a matching SUMMARY"

# Committed files on disk must be exactly the real source files.
disk_count="$(find "$dest_path" -type f ! -path "$dest_path/_ingest_receipts/*" ! -path "$dest_path/_ingest_staging/*" | wc -l | tr -d ' ')"
[[ "$disk_count" == "$real_media_count" ]] || release_die "expected $real_media_count committed files on disk, found $disk_count"
disk_hashes="$(find "$dest_path" -type f ! -path "$dest_path/_ingest_receipts/*" ! -path "$dest_path/_ingest_staging/*" -print0 | xargs -0 shasum -a 256 | awk '{print $1}' | sort)"
[[ "$disk_hashes" == "$source_hashes_expected" ]] || release_die "committed file hashes differ from the real source file hashes"

if find "$dest_path" \( -name 'secret.JPG' -o -name 'hidden.JPG' -o -name 'escape.JPG' -o -name 'linkdir' \) | grep -q .; then
    release_die "symlink target or link name leaked into the destination library"
fi

# I-1: the whole source card, its symlinks and the external targets are unchanged.
write_tree_state "$source_path" "$temp_root/source-after.tsv"
write_tree_state "$external_root" "$temp_root/external-after.tsv"
diff -u "$temp_root/source-before.tsv" "$temp_root/source-after.tsv" >/dev/null || release_die "source card changed during ingest (I-1)"
diff -u "$temp_root/external-before.tsv" "$temp_root/external-after.tsv" >/dev/null || release_die "symlink targets outside the card changed during ingest"
[[ -L "$source_path/DCIM/escape.JPG" ]] || release_die "source symlink escape.JPG was mutated"
[[ -L "$source_path/DCIM/linkdir" ]] || release_die "source symlink linkdir was mutated"

# Destination symlink rejection (ADR-012): pre-copy plan probe rejects symlink target with exit code 4 and no staging folder.
dest_symlink_source="$temp_root/dest-symlink-source"
dest_symlink_target="$temp_root/dest-symlink-dest"
mkdir -p "$dest_symlink_source/DCIM" "$dest_symlink_target"
print -n "dest-symlink-payload" > "$dest_symlink_source/DCIM/LINK.JPG"
seed_output="$("$binary" --source "$dest_symlink_source" --dest "$dest_symlink_target" --json)"
seeded_final_path="$(print -r -- "$seed_output" | jq -s '.[-1]' | jq -r '.receipt.path')"
committed_path="$(jq -r 'select(.event_type == "FILE_COMMITTED" and .data.status == "committed") | .data.final_path' "$seeded_final_path" | head -n 1)"
[[ -n "$committed_path" && -f "$committed_path" ]] || release_die "failed to find committed file for destination symlink check"
rm -f "$committed_path"
ln -s "$external_root/secret.JPG" "$committed_path"

set +e
symlink_dest_output="$("$binary" --source "$dest_symlink_source" --dest "$dest_symlink_target" --json)"
symlink_dest_exit=$?
set -e
[[ "$symlink_dest_exit" == "4" ]] || release_die "expected exit code 4 (plan failure) for destination symlink, got $symlink_dest_exit: $symlink_dest_output"
symlink_dest_json="$(print -r -- "$symlink_dest_output" | jq -s '.[-1]')"
[[ "$(print -r -- "$symlink_dest_json" | jq -r '.failure.phase')" == "plan" ]] || release_die "expected failure.phase=plan for destination symlink"
symlink_staging_path="$(print -r -- "$symlink_dest_json" | jq -r '.staging_session_path')"
[[ ! -e "$symlink_staging_path" ]] || release_die "destination symlink plan failure must not create staging folder: $symlink_staging_path"

release_note "Deterministic symlink skip-and-warn E2E check passed."
