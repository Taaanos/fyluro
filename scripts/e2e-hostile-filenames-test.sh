#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

function usage() {
    cat <<'EOF'
Time-boxed check for hostile source filenames beyond symlinks (RT-P2-04 / E2E-042):
a max-length filename, a Unicode RTL-override extension-spoofing filename, and a
control-character/ANSI-injection filename, on a real disk image.

Uses HFS+ rather than exFAT (the more realistic SD-card format): this
environment's exFAT/FAT-family hdiutil driver was observed to fail
"Operation not permitted" persistently (not transient -- 5+ retries with
backoff still failed) while HFS+ creation succeeded reliably every time, a
localized environment/driver issue unrelated to fyluro. The code paths
under test (extension-based media-type classification in
SourceScannerTraversal.swift, scan candidate counting, human-vs-JSON-mode
output escaping) are filesystem-agnostic Swift/Foundation logic with no
HFS+-specific branches, so this substitution does not weaken what's being
verified. exFAT/APFS are not re-tested here since this is a secondary,
lower-priority check -- re-run on exFAT in an environment where that
driver behaves, if a filesystem-specific difference is ever suspected.

Usage:
  scripts/e2e-hostile-filenames-test.sh
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

release_require_command swift
release_require_command jq
release_require_command python3
release_require_command hdiutil

binary="$RELEASE_REPO_ROOT/.build/debug/fyluro"
release_ensure_debug_fyluro_binary "hostile-filenames E2E"

# (a) Max-length filename: exFAT/HFS+/APFS all cap at 255 UTF-16 code units
# per path component.
max_len_name="$(python3 -c "print('L' * 250 + '.jpg')")"

# (b) RTL-override extension-spoofing: true trailing extension is really
# ".mp4" (so fyluro should classify it as a video), but a U+202E
# (RIGHT-TO-LEFT OVERRIDE) earlier in the name makes a terminal/renderer
# display the tail reversed, visually suggesting a different extension.
rtl_name="$(python3 -c "print('IMG_1234' + '‮' + '4pm.gpj' + '.mp4')")"

# (c) Raw control character / ANSI escape sequence in a filename.
control_name="$(python3 -c "print('IMG_' + '\x1b[2J\x1b[31mHACKED\x1b[0m' + '_5678.jpg')")"

temp_root="$(mktemp -d "${TMPDIR:-/tmp}/fyluro-e2e-hostile-names.XXXXXX")"
mounted_volumes_file="$temp_root/.mounted_volumes"
: > "$mounted_volumes_file"

function cleanup() {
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
    rm -rf "$temp_root"
}
trap cleanup EXIT

function attach_volume() {
    local fs_type="$1"
    local label="$2"
    local image_path="$temp_root/${label}.dmg"
    local mount_point="$temp_root/${label}_mount"
    mkdir -p "$mount_point"

    # hdiutil's exFAT/FAT-family disk-image creation has been observed to
    # fail intermittently with "Operation not permitted" for no discernible
    # reason (not tied to volume name, casing, or TMPDIR location -- retrying
    # the identical command shortly after often succeeds). Retry rather than
    # fail the whole check on a transient hiccup.
    local attempt
    local created=0
    for attempt in 1 2 3 4 5; do
        if hdiutil create -size 64m -fs "$fs_type" -volname "$label" "$image_path" -quiet 2>/dev/null; then
            created=1
            break
        fi
        release_note "hdiutil create attempt $attempt failed, retrying..."
        sleep 2
    done
    (( created )) || release_die "hdiutil create failed after 5 attempts (transient environment issue, not a fyluro bug)"

    hdiutil attach "$image_path" -mountpoint "$mount_point" -quiet
    print -r -- "$mount_point" >> "$mounted_volumes_file"
    print -r -- "$mount_point"
}

dest_root="$(attach_volume "HFS+" "hostilenames")"
dcim="$dest_root/DCIM"
mkdir -p "$dcim"

print -n "fake-jpeg-bytes-max-length" > "$dcim/$max_len_name"
print -n "fake-mp4-bytes-rtl-spoof" > "$dcim/$rtl_name"
print -n "fake-jpeg-bytes-control-char" > "$dcim/$control_name"

created_count="$(find "$dcim" -type f | wc -l | tr -d ' ')"
release_note "Created $created_count hostile-named files on HFS+."
[[ "$created_count" == "3" ]] || release_die "expected 3 hostile-named files to be created, filesystem accepted $created_count"

dest="$temp_root/dest"
mkdir -p "$dest"

release_note "Running JSON-mode dry-run scan..."
json_output="$("$binary" --source "$dest_root" --dest "$dest" --json --dry-run)"
candidate_count="$(print -r -- "$json_output" | jq -s '.[-1].counts.candidates')"
release_note "Candidates scanned: $candidate_count (expected 3, no silent drop)"
[[ "$candidate_count" == "3" ]] || release_die "expected all 3 hostile-named files to be scanned as candidates, got $candidate_count"

# The RTL-override file's TRUE trailing extension is ".mp4" -- confirm it is
# classified as a video (not fooled into being treated as a photo by the
# visually-spoofed tail), i.e. exactly 1 of the 3 candidates is a video.
video_count="$(print -r -- "$json_output" | jq -s '.[-1].counts.videos')"
release_note "Videos scanned: $video_count (expected 1 -- the RTL-override file's true .mp4 extension)"
[[ "$video_count" == "1" ]] || release_die "expected the RTL-override file to be classified as a video by its true extension, got video_count=$video_count"

# JSON output must not contain a literal unescaped control byte (standard
# JSON string escaping is expected to handle this by construction). macOS's
# BSD grep has no -P, so match the raw ESC byte via ANSI-C quoting instead.
if print -r -- "$json_output" | grep -q $'\x1b'; then
    release_die "JSON output contains a literal unescaped ESC byte -- JSON encoding should have escaped it"
fi
release_note "[json mode] no literal unescaped control bytes found (escaped correctly)."

release_note "Running human-mode verbose dry-run scan..."
human_output="$("$binary" --source "$dest_root" --dest "$dest" --dry-run --verbose 2>&1)"

if print -r -- "$human_output" | grep -q $'\x1b'; then
    release_die "human-mode dry-run output contains raw ESC byte"
fi

if print -r -- "$human_output" | grep -q '‮'; then
    release_die "human-mode dry-run output contains raw U+202E bidi override"
fi

release_note "Running verbose ingest to verify terminal log sanitization and exact NDJSON receipt..."
ingest_dest="$temp_root/ingest_dest"
mkdir -p "$ingest_dest"
ingest_output="$("$binary" --source "$dest_root" --dest "$ingest_dest" --verbose 2>&1)"

if print -r -- "$ingest_output" | grep -q $'\x1b'; then
    release_die "verbose ingest terminal output contains raw ESC byte"
fi

if print -r -- "$ingest_output" | grep -q '‮'; then
    release_die "verbose ingest terminal output contains raw U+202E bidi override"
fi

if ! print -r -- "$ingest_output" | grep -qF '\u{202E}'; then
    release_die "verbose ingest terminal output did not emit escaped U+202E marker"
fi

receipt_file="$(find "$ingest_dest/_ingest_receipts" -name '*.ndjson' | head -n 1)"
[[ -n "$receipt_file" ]] || release_die "missing NDJSON receipt in $ingest_dest/_ingest_receipts"
if ! grep -q '‮' "$receipt_file"; then
    release_die "NDJSON receipt did not preserve exact raw U+202E source path"
fi
jq -e -s '
    ([.[] | select(.event_type == "SUMMARY")] | last) as $s
    | $s != null and $s.data.verified_ok == true
      and $s.data.totals_by_outcome.committed == 3
      and $s.data.totals_by_outcome.errors == 0
' "$receipt_file" >/dev/null || release_die "receipt is not valid NDJSON with SUMMARY committed=3, errors=0, verified_ok=true"

library_files=("${(@f)$(find "$ingest_dest" -type f ! -path "$ingest_dest/_ingest_receipts/*" ! -path "$ingest_dest/_ingest_staging/*")}")
[[ "${#library_files[@]}" == "3" ]] || release_die "expected exactly 3 committed files on disk, found ${#library_files[@]}"

function assert_committed_file() {
    local name="$1" expected_bytes="$2" expected_dir="$3"
    # Match by basename in zsh: find -name would treat the [ ] in the hostile name as a glob.
    local -a matches=()
    local candidate
    for candidate in "${library_files[@]}"; do
        [[ "${candidate:t}" == "$name" ]] && matches+=("$candidate")
    done
    [[ "${#matches[@]}" == "1" ]] || release_die "expected exactly one committed copy of a hostile-named file (${expected_dir}), found ${#matches[@]}"
    [[ "$(<"${matches[1]}")" == "$expected_bytes" ]] || release_die "committed hostile-named file (${expected_dir}) has wrong bytes"
    [[ "${matches[1]}" == */"$expected_dir"/* ]] || release_die "committed hostile-named file landed outside /$expected_dir/: ${matches[1]}"
}
assert_committed_file "$max_len_name" "fake-jpeg-bytes-max-length" "Photos"
assert_committed_file "$rtl_name" "fake-mp4-bytes-rtl-spoof" "Videos"
assert_committed_file "$control_name" "fake-jpeg-bytes-control-char" "Photos"

# Hostile destination path: the human FinalSummaryRenderer prints the receipt
# path, so it must sanitize it.
escaped_ansi='\u{001B}[2J\u{001B}[31mHACKED\u{001B}[0m'
control_src="$temp_root/src_$control_name"
control_dest="$temp_root/dest_$control_name"
mkdir -p "$control_src" "$control_dest"
print -n "fake-mp4-bytes-ctrl" > "$control_src/${control_name%.jpg}.mp4"
ln -s "/nonexistent/target" "$control_src/link_${control_name}"
set +e
ctrl_ingest_output="$("$binary" --source "$control_src" --dest "$control_dest" --verbose 2>&1)"
ctrl_exit=$?
set -e
[[ "$ctrl_exit" == "0" ]] || release_die "control-sequence ingest expected exit 0, got $ctrl_exit"
if print -r -- "$ctrl_ingest_output" | grep -q $'\x1b'; then
    release_die "control-sequence ingest output contains raw ESC byte"
fi
if ! print -r -- "$ctrl_ingest_output" | grep -qF '\u{001B}[2J'; then
    release_die "control-sequence ingest output did not emit escaped ANSI sequence marker"
fi
if ! print -r -- "$ctrl_ingest_output" | grep '^Receipt:' | grep -qF "$escaped_ansi"; then
    release_die "human summary Receipt line did not escape the hostile destination path"
fi

# Failure path: renders the Failure block (reason and staging lines).
fail_dest="$temp_root/dest_fail_$control_name"
mkdir -p "$fail_dest"
set +e
fail_output="$(FYLURO_TEST_FAIL_COPY_ON_NTH_FILE=1 FYLURO_TEST_FAIL_COPY_ERROR_MESSAGE="fail_$control_name" "$binary" --source "$control_src" --dest "$fail_dest" --max-parallel-copies 1 2>&1)"
fail_exit=$?
set -e
[[ "$fail_exit" == "5" ]] || release_die "copy-failure ingest expected exit 5, got $fail_exit"
if print -r -- "$fail_output" | grep -q $'\x1b'; then
    release_die "failure summary output contains raw ESC byte"
fi
print -r -- "$fail_output" | grep '^- reason:' | grep -qF "$escaped_ansi" || release_die "failure summary reason line did not escape ANSI sequence"
print -r -- "$fail_output" | grep '^- staging:' | grep -qF "$escaped_ansi" || release_die "failure summary staging line did not escape ANSI sequence"

overlap_dest="$temp_root/overlap_check/sub_$control_name"
mkdir -p "$temp_root/overlap_check"
set +e
overlap_output="$("$binary" --source "$temp_root/overlap_check" --dest "$overlap_dest" 2>&1)"
overlap_exit=$?
set -e
[[ "$overlap_exit" != "0" ]] || release_die "overlapping source/destination must exit non-zero"
if print -r -- "$overlap_output" | grep -q $'\x1b'; then
    release_die "CLI volume error output contains raw ESC byte"
fi
if ! print -r -- "$overlap_output" | grep -qF "$escaped_ansi"; then
    release_die "CLI volume error output did not escape ANSI control sequence"
fi

release_note "Hostile-filenames E2E check passed (CLI output sanitized, receipts exact)."
