#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

function usage() {
    cat <<'EOF'
Build an Apple Silicon Fyluro.app bundle and zip it for GitHub Releases.

Usage:
  scripts/package-macos-app.sh --version <version>

Example:
  scripts/package-macos-app.sh --version 0.1.0
EOF
}

version=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)
            shift
            if [[ $# -eq 0 ]]; then
                usage >&2
                release_die "--version requires a value"
            fi
            version="$1"
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage >&2
            release_die "unknown argument: $1"
            ;;
    esac
    shift
done

if [[ -z "$version" ]]; then
    usage >&2
    release_die "--version is required"
fi

release_validate_version "$version"

bundle_name="${RELEASE_APP_NAME}.app"
app_bundle="$(release_app_bundle_path)"
dist_dir="$(dirname "$app_bundle")"
contents_dir="$app_bundle/Contents"
macos_dir="$contents_dir/MacOS"
resources_dir="$contents_dir/Resources"
plist_path="$contents_dir/Info.plist"
zip_path="$(release_zip_path "$version")"
zip_name="$(basename "$zip_path")"
checksum_path="$(release_checksum_path "$version")"
checksum_name="$(basename "$checksum_path")"

cd "$RELEASE_REPO_ROOT"

[[ -f "$RELEASE_ENTITLEMENTS_PATH" ]] || release_die "expected entitlements file not found at $RELEASE_ENTITLEMENTS_PATH"

echo "Building release binaries for ${RELEASE_ARCH}..."
# SwiftPM accepts a single --product per invocation. Build both explicitly
# so the bundled CLI and launcher are always from the same source revision.
swift build -c release --arch "$RELEASE_ARCH" --product "$RELEASE_CLI_EXECUTABLE"
swift build -c release --arch "$RELEASE_ARCH" --product "$RELEASE_LAUNCHER_EXECUTABLE"

bin_dir="$(swift build --show-bin-path -c release --arch "$RELEASE_ARCH")"
launcher_binary="$bin_dir/$RELEASE_LAUNCHER_EXECUTABLE"
cli_binary="$bin_dir/$RELEASE_CLI_EXECUTABLE"

[[ -x "$launcher_binary" ]] || release_die "expected launcher binary not found at $launcher_binary"
[[ -x "$cli_binary" ]] || release_die "expected CLI binary not found at $cli_binary"

rm -rf "$app_bundle"
rm -f "$zip_path" "$checksum_path"
mkdir -p "$macos_dir" "$resources_dir"

cp "$launcher_binary" "$macos_dir/$RELEASE_LAUNCHER_EXECUTABLE"
cp "$cli_binary" "$macos_dir/$RELEASE_CLI_EXECUTABLE"
chmod 755 "$macos_dir/$RELEASE_LAUNCHER_EXECUTABLE" "$macos_dir/$RELEASE_CLI_EXECUTABLE"

release_compile_app_icon "$resources_dir"

release_write_info_plist \
    "$plist_path" \
    "$RELEASE_APP_NAME" \
    "$RELEASE_APP_NAME" \
    "$RELEASE_BUNDLE_IDENTIFIER" \
    "$version" \
    --with-icon \
    --with-usage-descriptions

echo "Signing bundled CLI and app bundle (ad-hoc, App Sandbox on launcher)..."
/usr/bin/codesign --force --sign - "$macos_dir/$RELEASE_CLI_EXECUTABLE"
/usr/bin/codesign --force --sign - --entitlements "$RELEASE_ENTITLEMENTS_PATH" "$app_bundle"

echo "Creating zip archive..."
(
    cd "$dist_dir"
    /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$bundle_name" "$zip_name"
    /usr/bin/shasum -a 256 "$zip_name" > "$checksum_name"
)

echo "Created app bundle: $app_bundle"
echo "Created zip archive: $zip_path"
echo "Created checksum: $checksum_path"
