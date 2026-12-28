#!/bin/zsh

set -euo pipefail

function usage() {
    cat <<'EOF'
Capture real macOS window screenshots of Fyluro using an isolated dev-hooks build.

Usage:
  scripts/capture-screenshots.sh [options]
  scripts/capture-screenshots.sh -h

Options:
  --out <dir>                 Output directory (default: .tmp/screenshots/<YYYYMMDD-HHMMSS>).
  --preset <all|site>         Shot preset to capture (default: all).
  --appearance <dark|light|both>
                              Window appearance to force per-process (default: dark).
  --shots <comma-list>        Optional comma-separated shot name filter.
  --shadow                    Include native macOS window shadow.
  --no-shadow                 Exclude window shadow (default; passes -o to screencapture).
  --optimize                  Compress captured PNGs with pngquant when available.
  --skip-build                Reuse existing dist/Fyluro-screenshots.app.
  --build-only                Build dist/Fyluro-screenshots.app without launching.
  -h, --help                  Show this help.

Prerequisites:
  - Logged-in macOS desktop (window-server) session.
  - Screen Recording permission for the calling terminal in:
    System Settings -> Privacy & Security -> Screen Recording
EOF
}

out_dir=""
preset="all"
appearance="dark"
shots=""
shadow=0
optimize=0
skip_build=0
build_only=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --out)
            shift
            [[ $# -gt 0 ]] || { echo "error: --out requires a directory" >&2; exit 1; }
            out_dir="$1"
            ;;
        --preset)
            shift
            [[ $# -gt 0 ]] || { echo "error: --preset requires all or site" >&2; exit 1; }
            preset="$1"
            ;;
        --appearance)
            shift
            [[ $# -gt 0 ]] || { echo "error: --appearance requires dark, light, or both" >&2; exit 1; }
            appearance="$1"
            ;;
        --shots)
            shift
            [[ $# -gt 0 ]] || { echo "error: --shots requires a comma-separated list" >&2; exit 1; }
            shots="$1"
            ;;
        --shadow)
            shadow=1
            ;;
        --no-shadow)
            shadow=0
            ;;
        --optimize)
            optimize=1
            ;;
        --skip-build)
            skip_build=1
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

case "$preset" in
    all|site) ;;
    *) echo "error: invalid --preset '$preset' (expected all or site)" >&2; exit 1 ;;
esac

case "$appearance" in
    dark|light|both) ;;
    *) echo "error: invalid --appearance '$appearance' (expected dark, light, or both)" >&2; exit 1 ;;
esac

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
cd "$repo_root"

if [[ -z "$out_dir" ]]; then
    out_dir="$repo_root/.tmp/screenshots/$(date +%Y%m%d-%H%M%S)"
fi

launcher_executable="fyluro-launcher"
bundle_identifier="com.thanosam.fyluro.screenshots"
app_bundle="$repo_root/dist/Fyluro-screenshots.app"
contents_dir="$app_bundle/Contents"
macos_dir="$contents_dir/MacOS"
resources_dir="$contents_dir/Resources"
plist_path="$contents_dir/Info.plist"
launcher_binary_in_bundle="$macos_dir/$launcher_executable"
icon_source="$repo_root/assets/macos/AppIcon.icon"

if (( ! skip_build )); then
    echo "Building screenshot harness app (FYLURO_DEV_HOOKS)..." >&2
    swift build -Xswiftc -DFYLURO_DEV_HOOKS --product "$launcher_executable" >/dev/null
    bin_dir="$(swift build -Xswiftc -DFYLURO_DEV_HOOKS --show-bin-path)"
    launcher_binary="$bin_dir/$launcher_executable"
    if [[ ! -x "$launcher_binary" ]]; then
        echo "error: launcher binary not found at $launcher_binary" >&2
        exit 1
    fi

    rm -rf "$app_bundle"
    mkdir -p "$macos_dir" "$resources_dir"
    cp "$launcher_binary" "$launcher_binary_in_bundle"
    chmod 755 "$launcher_binary_in_bundle"

    icon_entries=""
    if [[ -d "$icon_source" ]] && command -v xcrun >/dev/null 2>&1; then
        icon_temp_root="$(mktemp -d "${TMPDIR:-/tmp}/fyluro-ss-icon.XXXXXX")"
        if xcrun actool "$icon_source" \
            --compile "$icon_temp_root" \
            --output-format human-readable-text \
            --notices --warnings --errors \
            --output-partial-info-plist "$icon_temp_root/partial.plist" \
            --app-icon "AppIcon" \
            --include-all-app-icons \
            --enable-on-demand-resources NO \
            --development-region en \
            --target-device mac \
            --platform macosx \
            --minimum-deployment-target 26.0 >/dev/null 2>&1; then
            for compiled in Assets.car AppIcon.icns; do
                if [[ -f "$icon_temp_root/$compiled" ]]; then
                    cp "$icon_temp_root/$compiled" "$resources_dir/$compiled"
                fi
            done
            icon_entries=$'    <key>CFBundleIconFile</key>\n    <string>AppIcon</string>\n    <key>CFBundleIconName</key>\n    <string>AppIcon</string>'
        else
            echo "warning: could not compile AppIcon.icon; continuing without app icon." >&2
        fi
        rm -rf "$icon_temp_root"
    fi

    cat > "$plist_path" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Fyluro</string>
    <key>CFBundleExecutable</key>
    <string>${launcher_executable}</string>
    <key>CFBundleIdentifier</key>
    <string>${bundle_identifier}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Fyluro</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.0.0-screenshots</string>
    <key>CFBundleVersion</key>
    <string>0.0.0-screenshots</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
${icon_entries}
</dict>
</plist>
EOF
fi

if (( build_only )); then
    echo "Built $app_bundle (not launched)." >&2
    exit 0
fi

if [[ ! -d "$app_bundle" ]]; then
    echo "error: app bundle not found at $app_bundle (run without --skip-build)" >&2
    exit 1
fi

command -v screencapture >/dev/null 2>&1 || { echo "error: screencapture not found" >&2; exit 1; }
command -v open >/dev/null 2>&1 || { echo "error: open not found" >&2; exit 1; }

if [[ "$preset" == "site" ]] && ! command -v exiftool >/dev/null 2>&1; then
    echo "error: exiftool is required for --preset site to strip PNG metadata" >&2
    exit 1
fi

mkdir -p "$out_dir"
out_dir="$(cd "$out_dir" && pwd)"

suite_name="com.thanosam.fyluro.screenshots.$$.$(date +%s)"
app_pid=""

function cleanup() {
    if [[ -n "$app_pid" ]]; then
        kill "$app_pid" 2>/dev/null || true
    fi
    pkill -f "$launcher_binary_in_bundle" 2>/dev/null || true
    defaults delete "$suite_name" 2>/dev/null || true
    rm -f "${TMPDIR:-/tmp}/fyluro-dev-path-templates-${suite_name}.json" \
          "${TMPDIR:-/tmp}/fyluro-dev-path-scheme-cache-${suite_name}.plist" \
          "${TMPDIR:-/tmp}/fyluro-dev-camera-catalog-${suite_name}.json" \
          "$out_dir/capture.tmp.png" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

if pgrep -f "$launcher_binary_in_bundle" >/dev/null 2>&1; then
    pkill -f "$launcher_binary_in_bundle" || true
    sleep 0.5
fi

typeset -a open_args
open_args=(
    -n -W
    --env "FYLURO_DEV_DEFAULTS_SUITE=${suite_name}"
    --env "FYLURO_DEV_SCREENSHOTS_DIR=${out_dir}"
    --env "FYLURO_DEV_SCREENSHOTS_PRESET=${preset}"
    --env "FYLURO_DEV_SCREENSHOTS_APPEARANCE=${appearance}"
)
if [[ -n "$shots" ]]; then
    open_args+=(--env "FYLURO_DEV_SCREENSHOTS_SHOTS=${shots}")
fi

rm -f "$out_dir/done" "$out_dir/error.txt" "$out_dir"/req-*.json

open "${open_args[@]}" "$app_bundle" --args -AppleLanguages '(en)' -AppleLocale en_US &
app_pid=$!

function parse_request() {
    local file="$1"
    local field="$2"
    if command -v jq >/dev/null 2>&1; then
        jq -r ".$field" "$file"
    else
        python3 -c "import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])" "$file" "$field"
    fi
}

count=0
while true; do
    request="$out_dir/req-${count}.json"
    if [[ -f "$request" ]]; then
        window_id="$(parse_request "$request" window)"
        image_rel="$(parse_request "$request" image)"
        target_path="$out_dir/$image_rel"
        mkdir -p "$(dirname "$target_path")"

        typeset -a cap_args
        cap_args=("-l${window_id}" "-x")
        if (( ! shadow )); then
            cap_args+=("-o")
        fi

        tmp_png="$out_dir/capture.tmp.png"
        rm -f "$tmp_png"
        captured=0
        for try in 1 2 3 4 5; do
            if screencapture "${cap_args[@]}" "$tmp_png" 2>/dev/null && [[ -f "$tmp_png" ]]; then
                captured=1
                break
            fi
            sleep 0.3
        done

        if (( ! captured )); then
            echo "error: cannot capture window $window_id for $image_rel." >&2
            echo "Grant Screen Recording permission to this terminal in System Settings -> Privacy & Security -> Screen Recording." >&2
            exit 1
        fi

        if command -v exiftool >/dev/null 2>&1; then
            exiftool -all= -overwrite_original -q "$tmp_png"
        fi

        if (( optimize )) && command -v pngquant >/dev/null 2>&1; then
            pngquant --force --ext .png --quality=80-95 --skip-if-larger "$tmp_png" >/dev/null 2>&1 || true
        fi

        mv "$tmp_png" "$target_path"
        rm -f "$request"
        count=$((count + 1))
        continue
    fi

    if [[ -f "$out_dir/done" ]]; then
        break
    fi

    if ! kill -0 "$app_pid" 2>/dev/null; then
        break
    fi

    sleep 0.05
done

wait "$app_pid" 2>/dev/null || true
app_pid=""

if [[ -f "$out_dir/error.txt" ]]; then
    echo "error: screenshot driver reported:" >&2
    cat "$out_dir/error.txt" >&2
    exit 1
fi

if [[ ! -f "$out_dir/done" ]]; then
    echo "error: screenshot run exited before completing ($out_dir)" >&2
    exit 1
fi

rm -f "$out_dir/done"
echo "Captured $count screenshot(s) in $out_dir"
