#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/e2e-common.sh"

function usage() {
    cat <<'EOF'
Run real hdiutil disk-image E2E checks for CLI --eject (ST-2 / KI-17).

Usage:
  scripts/e2e-eject-test.sh

Verifies:
  1. Verified ingest from a mounted volume root unmounts it cleanly and keeps
     source bytes identical (I-1).
  2. Verified ingest from a subfolder unmounts its parent volume cleanly.
  3. Dry run with --eject skips unmount and leaves the volume mounted.
  4. Busy volume fails eject without force-unmounting while keeping exit code 0.
  5. Two APFS containers on one GPT physical disk image (KI-17):
     - source -> sibling APFS container skips eject (samePhysicalDeviceAsDestination).
     - source -> host destination unmounts only source while leaving the sibling
       APFS container mounted.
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
release_require_command diskutil
release_enable_swift_local_caches

binary="$RELEASE_REPO_ROOT/.build/debug/fyluro"
release_ensure_debug_fyluro_binary "eject E2E"

temp_root="$(mktemp -d "${TMPDIR:-/tmp}/fyluro-e2e-eject.XXXXXX")"
mounted_volumes_file="$temp_root/.mounted_volumes"
whole_devs_file="$temp_root/.whole_devs"
: > "$mounted_volumes_file"
: > "$whole_devs_file"

typeset -a holder_pids
holder_pids=()

function kill_holders() {
    local pid
    for pid in "${holder_pids[@]}"; do
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    done
    holder_pids=()
}

function cleanup() {
    kill_holders
    local dev attempt
    if [[ -f "$whole_devs_file" ]]; then
        while IFS= read -r dev; do
            [[ -n "$dev" ]] || continue
            for attempt in 1 2 3 4 5; do
                hdiutil detach "$dev" -force -quiet 2>/dev/null && break
                sleep 1
            done
        done < "$whole_devs_file"
    fi
    e2e_detach_mounted_volumes "$mounted_volumes_file"
    rm -rf "$temp_root"
}
trap cleanup EXIT

function is_mounted() {
    python3 -c 'import os,sys; sys.exit(0 if os.path.ismount(sys.argv[1]) else 1)' "$1"
}

function wait_for_unmount() {
    local mount_path="$1"
    local attempt
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        if ! is_mounted "$mount_path"; then
            return 0
        fi
        sleep 0.2
    done
    return 1
}

function run_eject_ingest() {
    local source_dir="$1"
    local dest_dir="$2"
    shift 2
    local output
    set +e
    output="$("$binary" --source "$source_dir" --dest "$dest_dir" "$@" --json)"
    local exit_code=$?
    set -e
    [[ "$exit_code" == "0" ]] || release_die "ingest failed unexpectedly (exit $exit_code) for source=$source_dir dest=$dest_dir: $output"
    e2e_extract_final_json "$output"
}

function assert_field() {
    local json="$1"
    local field="$2"
    local expected="$3"
    local context="$4"
    local actual
    actual="$(print -r -- "$json" | jq -r "$field")"
    [[ "$actual" == "$expected" ]] || release_die "$context: expected $field=$expected, got $actual"
}

# Scenario 1: Mount root verified ingest unmounts cleanly and preserves source bytes (I-1).
release_note "[1/5] Mount-root verified ingest with --eject..."
src1_img="$temp_root/eject_root.dmg"
src1_mount="$temp_root/eject_root_mount"
mkdir -p "$src1_mount"
hdiutil create -size 64m -fs "HFS+" -volname "FyluroEject1" "$src1_img" -quiet
hdiutil attach "$src1_img" -mountpoint "$src1_mount" -quiet
print -r -- "$src1_mount" >> "$mounted_volumes_file"
mkdir -p "$src1_mount/DCIM"
print -n "eject-root-media-bytes" > "$src1_mount/DCIM/IMG_0001.JPG"
manifest1_before="$temp_root/manifest1_before.txt"
e2e_write_tree_manifest "$src1_mount" "$manifest1_before"

dest1="$temp_root/dest1"
mkdir -p "$dest1"
result1="$(run_eject_ingest "$src1_mount" "$dest1" --eject)"
assert_field "$result1" ".status" "completed" "[1/5] mount root"
assert_field "$result1" ".counts.committed" "1" "[1/5] mount root"
assert_field "$result1" ".counts.errors" "0" "[1/5] mount root"
assert_field "$result1" ".eject.requested" "true" "[1/5] mount root"
assert_field "$result1" ".eject.status" "ejected" "[1/5] mount root"
wait_for_unmount "$src1_mount" || release_die "[1/5] mount root volume is still mounted after eject"

verify1_mount="$temp_root/eject_root_verify"
mkdir -p "$verify1_mount"
hdiutil attach "$src1_img" -readonly -mountpoint "$verify1_mount" -quiet
print -r -- "$verify1_mount" >> "$mounted_volumes_file"
manifest1_after="$temp_root/manifest1_after.txt"
e2e_write_tree_manifest "$verify1_mount" "$manifest1_after"
# Ignore macOS fseventsd bookkeeping created during normal unmount.
diff -u <(grep -v '^\./\.fseventsd' "$manifest1_before") <(grep -v '^\./\.fseventsd' "$manifest1_after") || release_die "[1/5] source manifest changed (I-1 violation)"
hdiutil detach "$verify1_mount" -quiet

# Scenario 2: Subfolder verified ingest unmounts parent volume cleanly.
release_note "[2/5] Subfolder verified ingest with --eject..."
src2_img="$temp_root/eject_sub.dmg"
src2_mount="$temp_root/eject_sub_mount"
mkdir -p "$src2_mount"
hdiutil create -size 64m -fs "HFS+" -volname "FyluroEject2" "$src2_img" -quiet
hdiutil attach "$src2_img" -mountpoint "$src2_mount" -quiet
print -r -- "$src2_mount" >> "$mounted_volumes_file"
mkdir -p "$src2_mount/DCIM"
print -n "eject-subfolder-media-bytes" > "$src2_mount/DCIM/IMG_0002.JPG"

dest2="$temp_root/dest2"
mkdir -p "$dest2"
result2="$(run_eject_ingest "$src2_mount/DCIM" "$dest2" --eject)"
assert_field "$result2" ".status" "completed" "[2/5] subfolder"
assert_field "$result2" ".eject.status" "ejected" "[2/5] subfolder"
wait_for_unmount "$src2_mount" || release_die "[2/5] parent volume is still mounted after subfolder eject"

# Scenario 3: Dry-run with --eject skips unmount.
release_note "[3/5] Dry-run with --eject skips unmount..."
src3_img="$temp_root/eject_dryrun.dmg"
src3_mount="$temp_root/eject_dryrun_mount"
mkdir -p "$src3_mount"
hdiutil create -size 64m -fs "HFS+" -volname "FyluroEject3" "$src3_img" -quiet
hdiutil attach "$src3_img" -mountpoint "$src3_mount" -quiet
print -r -- "$src3_mount" >> "$mounted_volumes_file"
mkdir -p "$src3_mount/DCIM"
print -n "eject-dryrun-media-bytes" > "$src3_mount/DCIM/IMG_0003.JPG"

dest3="$temp_root/dest3"
mkdir -p "$dest3"
result3="$(run_eject_ingest "$src3_mount" "$dest3" --dry-run --eject)"
assert_field "$result3" ".status" "completed" "[3/5] dry run"
assert_field "$result3" ".eject.status" "skipped" "[3/5] dry run"
assert_field "$result3" ".eject.reason" "dry run does not verify copied files" "[3/5] dry run"
is_mounted "$src3_mount" || release_die "[3/5] dry run unexpectedly unmounted source volume"

# Scenario 4: Busy volume fails eject gracefully without force-unmount (exit 0).
release_note "[4/5] Busy volume fails eject without force-unmount..."
(cd "$src3_mount" && sleep 60) &
holder_pid=$!
holder_pids+=("$holder_pid")
sleep 0.3

dest4="$temp_root/dest4"
mkdir -p "$dest4"
result4="$(run_eject_ingest "$src3_mount" "$dest4" --eject)"
assert_field "$result4" ".status" "completed" "[4/5] busy volume"
assert_field "$result4" ".counts.committed" "1" "[4/5] busy volume"
assert_field "$result4" ".eject.status" "failed" "[4/5] busy volume"
busy_reason="$(print -r -- "$result4" | jq -r '.eject.reason // ""')"
[[ -n "$busy_reason" ]] || release_die "[4/5] expected non-empty eject.reason for busy volume"
is_mounted "$src3_mount" || release_die "[4/5] busy volume was force-unmounted"

kill_holders
hdiutil detach "$src3_mount" -quiet

# Scenario 5: Two APFS containers on one GPT physical disk image (KI-17).
release_note "[5/5] Dual APFS containers on one GPT disk image (KI-17)..."
dual_img="$temp_root/dual_apfs.dmg"
hdiutil create -size 128m -layout GPTSPUD -fs "HFS+" -volname "FyluroDualSeed" "$dual_img" -quiet
attach_plist="$(hdiutil attach -nomount -plist "$dual_img")"
whole_dev="$(python3 -c '
import plistlib, sys
data = plistlib.loads(sys.stdin.buffer.read())
for ent in data.get("system-entities", []):
    if ent.get("content-hint") == "GUID_partition_scheme" or not ent.get("content-hint"):
        dev = ent.get("dev-entry", "")
        if dev.startswith("/dev/disk") and "s" not in dev[len("/dev/disk"):]:
            print(dev)
            break
' <<< "$attach_plist")"
[[ -n "$whole_dev" ]] || release_die "[5/5] could not determine whole disk device for dual_apfs.dmg"
print -r -- "$whole_dev" >> "$whole_devs_file"

diskutil partitionDisk "$whole_dev" 2 GPT APFS FyluroSrcA 64m APFS FyluroDstB R >/dev/null

# Find the two synthesized APFS volume devices backed by partitions of whole_dev.
apfs_info="$(python3 -c '
import plistlib, subprocess, sys
whole_name = sys.argv[1].removeprefix("/dev/")
raw = subprocess.check_output(["diskutil", "list", "-plist"])
data = plistlib.loads(raw)
for name in ("FyluroSrcA", "FyluroDstB"):
    found = ""
    for disk in data.get("AllDisksAndPartitions", []):
        stores = [s.get("DeviceIdentifier", "") for s in disk.get("APFSPhysicalStores", [])]
        if not any(s.startswith(whole_name + "s") for s in stores):
            continue
        for vol in disk.get("APFSVolumes", []):
            if vol.get("VolumeName") == name:
                found = vol.get("DeviceIdentifier", "")
                break
        if found:
            break
    print(found)
' "$whole_dev")"

src_apfs_dev="$(print -r -- "$apfs_info" | sed -n '1p')"
dst_apfs_dev="$(print -r -- "$apfs_info" | sed -n '2p')"
[[ -n "$src_apfs_dev" && -n "$dst_apfs_dev" ]] || release_die "[5/5] could not locate APFS volumes on $whole_dev (got: $apfs_info)"

src_apfs_mount="$temp_root/apfs_src_mount"
dst_apfs_mount="$temp_root/apfs_dst_mount"
mkdir -p "$src_apfs_mount" "$dst_apfs_mount"

diskutil unmount "$src_apfs_dev" >/dev/null 2>&1 || true
diskutil unmount "$dst_apfs_dev" >/dev/null 2>&1 || true
diskutil mount -mountPoint "$src_apfs_mount" "$src_apfs_dev" >/dev/null
diskutil mount -mountPoint "$dst_apfs_mount" "$dst_apfs_dev" >/dev/null

mkdir -p "$src_apfs_mount/DCIM" "$dst_apfs_mount/library"
print -n "dual-apfs-media-bytes" > "$src_apfs_mount/DCIM/IMG_0005.JPG"

result5a="$(run_eject_ingest "$src_apfs_mount" "$dst_apfs_mount/library" --eject)"
assert_field "$result5a" ".status" "completed" "[5/5] dual APFS sibling dest"
assert_field "$result5a" ".eject.status" "skipped" "[5/5] dual APFS sibling dest"
assert_field "$result5a" ".eject.reason" "source and destination share the same physical disk" "[5/5] dual APFS sibling dest"
is_mounted "$src_apfs_mount" || release_die "[5/5] source APFS container was unexpectedly unmounted"
is_mounted "$dst_apfs_mount" || release_die "[5/5] sibling APFS container was unexpectedly unmounted"

host_dest5="$temp_root/dest5_host"
mkdir -p "$host_dest5"
result5b="$(run_eject_ingest "$src_apfs_mount" "$host_dest5" --eject)"
assert_field "$result5b" ".status" "completed" "[5/5] dual APFS host dest"
assert_field "$result5b" ".eject.status" "ejected" "[5/5] dual APFS host dest"
wait_for_unmount "$src_apfs_mount" || release_die "[5/5] source APFS container is still mounted after eject to host dest"
is_mounted "$dst_apfs_mount" || release_die "[5/5] sibling APFS container was ejected with source"

hdiutil detach "$whole_dev" -quiet

release_note "All 5 real disk-image eject E2E scenarios passed."
