#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

function usage() {
    cat <<'EOF'
Verify the packaged dist/Fyluro.app actually works, from a copy relocated
outside the repo. Testing in place can't distinguish a real fix from a
build-machine fallback that quietly "works" only where the app was built.
(FyluroCore no longer ships a SwiftPM resource bundle -- the camera catalog
is now a user file -- but if a bundled resource is ever added again, this is
the check that catches Bundle.module placement bugs.)

Usage:
  scripts/release-app-smoke-test.sh --version <version> [--with-launcher-check]

The script also verifies the shipped .zip against its .sha256 file and tests
the app unpacked from that .zip.

--with-launcher-check additionally launches the packaged fyluro-launcher
binary, checks that it stays alive for 5 seconds, and checks that it writes
no new crash report. It does NOT prove auto-scan: the App Sandbox, the
disk-image volume filter and -nobrowse mounts stop a fake card from
triggering it. Scan-on-launch is covered by the LauncherAppE2E* tests. This
check is NOT run by release-prepare.sh. It depends on window-server behavior.
EOF
}

version=""
with_launcher_check=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)
            shift
            [[ $# -gt 0 ]] || release_die "--version requires a value"
            version="$1"
            ;;
        --with-launcher-check)
            with_launcher_check=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            release_die "unknown argument: $1"
            ;;
    esac
    shift
done

[[ -n "$version" ]] || release_die "--version is required"
release_validate_version "$version"

release_require_command jq
release_require_command shasum
release_require_command ditto
release_require_command /usr/libexec/PlistBuddy

app_bundle_name="${RELEASE_APP_NAME}.app"
app_bundle_src="$(release_app_bundle_path)"

[[ -d "$app_bundle_src" ]] || release_die "packaged app bundle not found: $app_bundle_src (run scripts/package-macos-app.sh --version $version first)"

release_verify_assets "$version"
zip_path="$(release_zip_path "$version")"
checksum_path="$(release_checksum_path "$version")"

release_note "Verifying release archive checksum..."
(
    cd "$(dirname "$zip_path")"
    /usr/bin/shasum -a 256 -c "$(basename "$checksum_path")" >/dev/null
) || release_die "release archive failed sha256 verification: $checksum_path"

temp_root="$(mktemp -d "${TMPDIR:-/tmp}/fyluro-app-smoke.XXXXXX")"
temp_app_bundle="$temp_root/unpacked/$app_bundle_name"
launcher_pid=""

function cleanup() {
    if [[ -n "$launcher_pid" ]]; then
        kill "$launcher_pid" >/dev/null 2>&1 || true
        wait "$launcher_pid" 2>/dev/null || true
    fi
    rm -rf "$temp_root"
}

trap cleanup EXIT

# Test the app from the shipped archive, outside the repo. A copy of dist/Fyluro.app
# cannot catch a bad archive or a build-machine fallback.
release_note "Unpacking the shipped archive outside the repo..."
mkdir -p "$temp_root/unpacked"
/usr/bin/ditto -x -k "$zip_path" "$temp_root/unpacked"
[[ -d "$temp_app_bundle" ]] || release_die "archive did not contain $app_bundle_name: $zip_path"

info_plist="$temp_app_bundle/Contents/Info.plist"
[[ -f "$info_plist" ]] || release_die "unpacked app bundle missing Info.plist: $info_plist"

packaged_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info_plist" 2>/dev/null || true)"
[[ "$packaged_version" == "$version" ]] || release_die "packaged app version ($packaged_version) does not match requested version ($version); rerun scripts/package-macos-app.sh --version $version"

bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info_plist" 2>/dev/null || true)"
[[ "$bundle_id" == "$RELEASE_BUNDLE_IDENTIFIER" ]] || release_die "packaged app Info.plist CFBundleIdentifier is '$bundle_id', expected $RELEASE_BUNDLE_IDENTIFIER"

for icon_file in Assets.car "${RELEASE_ICON_NAME}.icns"; do
    [[ -f "$temp_app_bundle/Contents/Resources/$icon_file" ]] || release_die "packaged app bundle missing icon resource: $icon_file"
done
icon_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconName' "$info_plist" 2>/dev/null || true)"
[[ "$icon_name" == "$RELEASE_ICON_NAME" ]] || release_die "packaged app Info.plist CFBundleIconName is '$icon_name', expected $RELEASE_ICON_NAME"

/usr/bin/codesign --verify --deep --strict "$temp_app_bundle" || release_die "unpacked app bundle failed codesign verification"

cli_binary="$temp_app_bundle/Contents/MacOS/$RELEASE_CLI_EXECUTABLE"
[[ -x "$cli_binary" ]] || release_die "unpacked app bundle missing CLI binary: $cli_binary"

release_note "Running ingest smoke checks against the packaged CLI binary..."
release_smoke_run_ingest_fixture_suite "$cli_binary" "$temp_root/cli-smoke"

release_note "Packaged app CLI smoke checks passed."

if (( with_launcher_check )); then
    launcher_binary="$temp_app_bundle/Contents/MacOS/$RELEASE_LAUNCHER_EXECUTABLE"
    [[ -x "$launcher_binary" ]] || release_die "unpacked app bundle missing launcher binary: $launcher_binary"

    diagnostic_reports_dir="$HOME/Library/Logs/DiagnosticReports"
    launch_marker="$temp_root/launcher-marker"
    : > "$launch_marker"

    release_note "Launching packaged fyluro-launcher (clean-launch check only, no auto-scan claim)..."
    "$launcher_binary" >/dev/null 2>&1 &
    launcher_pid=$!

    sleep 5

    if ! kill -0 "$launcher_pid" 2>/dev/null; then
        launcher_pid=""
        release_die "fyluro-launcher exited or crashed during the launch check"
    fi

    if [[ -d "$diagnostic_reports_dir" ]]; then
        while IFS= read -r -d '' report; do
            if [[ "$report" -nt "$launch_marker" ]]; then
                release_die "fyluro-launcher produced a new crash report during the launch check: $report"
            fi
        done < <(find "$diagnostic_reports_dir" -maxdepth 1 \( -name 'fyluro-launcher-*' -o -name 'Fyluro-*' \) -print0 2>/dev/null)
    fi

    kill "$launcher_pid" >/dev/null 2>&1 || true
    wait "$launcher_pid" 2>/dev/null || true
    launcher_pid=""

    release_note "Packaged app launcher clean-launch check passed."
fi

release_note "Packaged app smoke checks passed."
