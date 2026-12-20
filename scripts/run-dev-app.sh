#!/bin/zsh

set -euo pipefail

function usage() {
    cat <<'EOF'
Build a debug Fyluro.app bundle and launch it for manual testing.

Usage:
  scripts/run-dev-app.sh [--dev-hooks] [--build-only]

Options:
  --dev-hooks   Compile with -DFYLURO_DEV_HOOKS and forward FYLURO_DEV_*
                environment variables to the launched app.
  --build-only  Build and assemble dist/Fyluro-dev.app without launching it.
  -h, --help    Show this help.

Forwarded environment variables (with --dev-hooks):
  FYLURO_DEV_SOURCE
  FYLURO_DEV_DESTINATION
  FYLURO_DEV_DEFAULTS_SUITE
  FYLURO_DEV_STATE_LOG

Builds the fyluro-launcher debug binary and wraps it in a minimal
Fyluro-dev.app bundle under dist/, then opens it. This is dev-only
(unsigned, no icon, no CLI, no zip) — for the real release bundle see
scripts/package-macos-app.sh.

A bare debug executable launched directly from the terminal doesn't
get normal window-server activation from macOS, so keyboard input
stays with the launching terminal instead of the app window. Wrapping
it in a proper .app bundle (with an Info.plist) and opening it via
`open` fixes that.
EOF
}

dev_hooks=0
build_only=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dev-hooks)
            dev_hooks=1
            ;;
        --build-only)
            build_only=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown argument: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
    shift
done

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
cd "$repo_root"

launcher_executable="fyluro-launcher"
bundle_identifier="com.thanosam.fyluro.dev"
app_bundle="$repo_root/dist/Fyluro-dev.app"
contents_dir="$app_bundle/Contents"
macos_dir="$contents_dir/MacOS"
plist_path="$contents_dir/Info.plist"
launcher_binary_in_bundle="$macos_dir/$launcher_executable"

# `open` on an already-running app just re-activates the existing process
# instead of launching the freshly-built one, so a previous run's window can
# stick around showing stale code. Quit it first.
if pgrep -f "$launcher_binary_in_bundle" >/dev/null 2>&1; then
    echo "Quitting existing Fyluro (Dev) instance..." >&2
    pkill -f "$launcher_binary_in_bundle" || true
    sleep 0.5
fi

typeset -a swift_build_flags
swift_build_flags=()
if (( dev_hooks )); then
    swift_build_flags=(-Xswiftc -DFYLURO_DEV_HOOKS)
    echo "Building debug launcher with FYLURO_DEV_HOOKS..." >&2
else
    echo "Building debug launcher..." >&2
fi

swift build "${swift_build_flags[@]}" --product "$launcher_executable" >/dev/null

bin_dir="$(swift build "${swift_build_flags[@]}" --show-bin-path)"
launcher_binary="$bin_dir/$launcher_executable"
if [[ ! -x "$launcher_binary" ]]; then
    echo "error: launcher binary not found at $launcher_binary" >&2
    exit 1
fi

resources_dir="$contents_dir/Resources"

rm -rf "$app_bundle"
mkdir -p "$macos_dir" "$resources_dir"
cp "$launcher_binary" "$macos_dir/$launcher_executable"
chmod 755 "$macos_dir/$launcher_executable"

cat > "$plist_path" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Fyluro (Dev)</string>
    <key>CFBundleExecutable</key>
    <string>${launcher_executable}</string>
    <key>CFBundleIdentifier</key>
    <string>${bundle_identifier}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Fyluro Dev</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.0.0-dev</string>
    <key>CFBundleVersion</key>
    <string>0.0.0-dev</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>Fyluro reads media files from your camera cards and external drives without modifying them, and writes organized copies to your chosen destination.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Fyluro accesses your Desktop folder only when you select it as a source or destination for media transfers.</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Fyluro accesses your Documents folder only when you select it as a source or destination for media transfers.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>Fyluro accesses your Downloads folder only when you select it as a source or destination for media transfers.</string>
    <key>NSNetworkVolumesUsageDescription</key>
    <string>Fyluro accesses network volumes only when you select one as a source or destination for media transfers.</string>
</dict>
</plist>
EOF

if (( build_only )); then
    echo "Built $app_bundle (not launched)." >&2
    exit 0
fi

typeset -a open_args
open_args=()
if (( dev_hooks )); then
    for var_name in FYLURO_DEV_SOURCE FYLURO_DEV_DESTINATION FYLURO_DEV_DEFAULTS_SUITE FYLURO_DEV_STATE_LOG; do
        var_value="${(P)var_name:-}"
        if [[ -n "$var_value" ]]; then
            open_args+=(--env "${var_name}=${var_value}")
        fi
    done
fi

echo "Launching $app_bundle ..." >&2
open "${open_args[@]}" "$app_bundle"
