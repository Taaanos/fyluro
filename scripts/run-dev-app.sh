#!/bin/zsh

set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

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
            usage >&2
            release_die "unknown argument: $1"
            ;;
    esac
    shift
done

cd "$RELEASE_REPO_ROOT"

bundle_identifier="${RELEASE_BUNDLE_IDENTIFIER}.dev"
app_bundle="$RELEASE_REPO_ROOT/dist/Fyluro-dev.app"
contents_dir="$app_bundle/Contents"
macos_dir="$contents_dir/MacOS"
plist_path="$contents_dir/Info.plist"
launcher_binary_in_bundle="$macos_dir/$RELEASE_LAUNCHER_EXECUTABLE"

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

swift build "${swift_build_flags[@]}" --product "$RELEASE_LAUNCHER_EXECUTABLE" >/dev/null

bin_dir="$(swift build "${swift_build_flags[@]}" --show-bin-path)"
launcher_binary="$bin_dir/$RELEASE_LAUNCHER_EXECUTABLE"
[[ -x "$launcher_binary" ]] || release_die "launcher binary not found at $launcher_binary"

resources_dir="$contents_dir/Resources"

rm -rf "$app_bundle"
mkdir -p "$macos_dir" "$resources_dir"
cp "$launcher_binary" "$macos_dir/$RELEASE_LAUNCHER_EXECUTABLE"
chmod 755 "$macos_dir/$RELEASE_LAUNCHER_EXECUTABLE"

release_write_info_plist \
    "$plist_path" \
    "Fyluro (Dev)" \
    "Fyluro Dev" \
    "$bundle_identifier" \
    "0.0.0-dev" \
    --with-usage-descriptions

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
