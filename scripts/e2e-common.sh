#!/bin/zsh

set -euo pipefail

if [[ -n "${_FYLURO_E2E_COMMON_LOADED:-}" ]]; then
    return 0
fi
typeset -gr _FYLURO_E2E_COMMON_LOADED=1

source "$(cd "$(dirname "${(%):-%N}")" && pwd)/release-common.sh"

function e2e_run_python_suite() {
    local script_name="$1"
    local build_label="$2"
    shift 2

    release_require_command python3
    release_require_command swift
    release_enable_swift_local_caches

    local binary="$RELEASE_REPO_ROOT/.build/debug/${RELEASE_CLI_EXECUTABLE}"
    release_ensure_debug_fyluro_binary "$build_label"

    python3 "$RELEASE_SCRIPT_DIR/$script_name" \
        --binary "$binary" \
        --repo-root "$RELEASE_REPO_ROOT" \
        "$@"
}

function e2e_extract_final_json() {
    release_smoke_extract_final_json "$1"
}

function e2e_count_library_files() {
    release_smoke_count_library_files "$1"
}

function e2e_library_file_hashes() {
    local dest_path="$1"
    find "$dest_path" -type f ! -path "$dest_path/_ingest_receipts/*" ! -path "$dest_path/_ingest_staging/*" -print0 \
        | xargs -0 shasum -a 256 \
        | awk '{print $1}' \
        | sort
}

# Full state of a tree (I-1): directories, symlinks with targets, and regular
# files with size, mtime, permissions, and SHA-256. An optional relative path
# (e.g. an unreadable chmod 000 file) is recorded with stat metadata only.
function e2e_write_tree_manifest() {
    local root="$1"
    local output_path="$2"
    local stat_only_rel_path="${3:-}"

    (
        cd "$root"
        find . -mindepth 1 -type d | sort
        find . -type l | sort | while IFS= read -r rel_path; do
            printf '%s\t->\t%s\n' "$rel_path" "$(readlink "$rel_path")"
        done
        if [[ -n "$stat_only_rel_path" ]]; then
            find . -type f ! -name '.DS_Store' ! -path "./${stat_only_rel_path}" -print0 | sort -z | while IFS= read -r -d '' rel_path; do
                printf '%s\t%s\t%s\t%s\t%s\n' \
                    "$rel_path" \
                    "$(stat -f '%z' "$rel_path")" \
                    "$(stat -f '%m' "$rel_path")" \
                    "$(stat -f '%Lp' "$rel_path")" \
                    "$(shasum -a 256 "$rel_path" | awk '{print $1}')"
            done
            stat -f '%N\t%z\t%m\t%Lp' "$stat_only_rel_path"
        else
            find . -type f ! -name '.DS_Store' -print0 | sort -z | while IFS= read -r -d '' rel_path; do
                printf '%s\t%s\t%s\t%s\t%s\n' \
                    "$rel_path" \
                    "$(stat -f '%z' "$rel_path")" \
                    "$(stat -f '%m' "$rel_path")" \
                    "$(stat -f '%Lp' "$rel_path")" \
                    "$(shasum -a 256 "$rel_path" | awk '{print $1}')"
            done
        fi
    ) > "$output_path"
}

function e2e_attach_disk_image() {
    local fs_type="$1"
    local label="$2"
    local temp_root="$3"
    local mounted_volumes_file="$4"
    local size="${5:-64m}"
    local image_path="$temp_root/${label}.dmg"
    local mount_point="$temp_root/${label}_mount"
    mkdir -p "$mount_point"

    # hdiutil's exFAT/FAT-family disk-image creation can fail intermittently
    # with "Operation not permitted" on macOS. Retry rather than fail the
    # whole check on a transient hiccup.
    local attempt
    local created=0
    for attempt in 1 2 3 4 5; do
        if hdiutil create -size "$size" -fs "$fs_type" -volname "$label" "$image_path" -quiet 2>/dev/null; then
            created=1
            break
        fi
        rm -f "$image_path"
        if (( attempt < 5 )); then
            release_note "hdiutil create attempt $attempt failed for $fs_type ($label), retrying..."
            sleep 2
        fi
    done
    (( created )) || release_die "hdiutil create failed after 5 attempts for $fs_type ($label) (transient environment issue, not a fyluro bug)"

    hdiutil attach "$image_path" -mountpoint "$mount_point" -quiet
    # Callers capture stdout via $(...), which runs this function in a subshell;
    # append to a file so the parent cleanup trap sees every mounted volume.
    print -r -- "$mount_point" >> "$mounted_volumes_file"
    print -r -- "$mount_point"
}

function e2e_detach_mounted_volumes() {
    local mounted_volumes_file="$1"
    local mount attempt
    if [[ -f "$mounted_volumes_file" ]]; then
        while IFS= read -r mount; do
            [[ -n "$mount" ]] || continue
            for attempt in 1 2 3 4 5; do
                hdiutil detach "$mount" -force -quiet 2>/dev/null && break
                sleep 1
            done
        done < "$mounted_volumes_file"
    fi
}
