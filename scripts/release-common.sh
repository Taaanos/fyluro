#!/bin/zsh

set -euo pipefail

if [[ -n "${_FYLURO_RELEASE_COMMON_LOADED:-}" ]]; then
    return 0
fi
typeset -gr _FYLURO_RELEASE_COMMON_LOADED=1

typeset -gr RELEASE_SCRIPT_DIR="$(cd "$(dirname "${(%):-%N}")" && pwd)"
typeset -gr RELEASE_REPO_ROOT="$(cd "$RELEASE_SCRIPT_DIR/.." && pwd)"
typeset -gr RELEASE_VERSION_FILE="$RELEASE_REPO_ROOT/VERSION"
typeset -gr RELEASE_CHANGELOG_FILE="$RELEASE_REPO_ROOT/CHANGELOG.md"
typeset -gr RELEASE_CHANGELOG_MARKER="<!-- release-sections -->"
typeset -gr RELEASE_APP_NAME="Fyluro"
typeset -gr RELEASE_ARCH="arm64"
typeset -gr RELEASE_LAUNCHER_EXECUTABLE="fyluro-launcher"
typeset -gr RELEASE_CLI_EXECUTABLE="fyluro"
typeset -gr RELEASE_BUNDLE_IDENTIFIER="com.thanosam.fyluro"
typeset -gr RELEASE_MINIMUM_MACOS="13.0"
typeset -gr RELEASE_ICON_NAME="AppIcon"
typeset -gr RELEASE_ICON_SOURCE="$RELEASE_REPO_ROOT/assets/macos/AppIcon.icon"
typeset -gr RELEASE_ENTITLEMENTS_PATH="$RELEASE_REPO_ROOT/assets/macos/Fyluro.entitlements"
typeset -gr RELEASE_GITHUB_REPO="Taaanos/fyluro"
typeset -gr RELEASE_HOMEPAGE_URL="https://fyluro.thanosam.com"
typeset -gr RELEASE_SWIFT_HOME="$RELEASE_REPO_ROOT/.tmp/home"
typeset -gr RELEASE_SWIFT_TMPDIR="$RELEASE_REPO_ROOT/.tmp/tmpdir"
typeset -gr RELEASE_SWIFT_CLANG_CACHE="$RELEASE_REPO_ROOT/.tmp/clang-module-cache"
typeset -gr RELEASE_SWIFT_PACKAGE_CACHE="$RELEASE_REPO_ROOT/.tmp/swiftpm-cache"
typeset -gr RELEASE_SWIFT_CONFIG_DIR="$RELEASE_REPO_ROOT/.tmp/swiftpm-config"
typeset -gr RELEASE_SWIFT_SECURITY_DIR="$RELEASE_REPO_ROOT/.tmp/swiftpm-security"

# Automated runs must never read a developer's real camera catalog
# (ROL-6 Section 6): point it at a path that doesn't exist (= empty catalog).
export FYLURO_CAMERA_CATALOG_PATH="${FYLURO_CAMERA_CATALOG_PATH:-$RELEASE_REPO_ROOT/.tmp/no-camera-catalog.json}"

function release_die() {
    echo "error: $*" >&2
    exit 1
}

function release_note() {
    echo "$*" >&2
}

function release_require_command() {
    local command_name="$1"
    command -v "$command_name" >/dev/null 2>&1 || release_die "required command not found: $command_name"
}

function release_validate_version() {
    local version="$1"
    [[ "$version" == <->.<->.<-> ]] || release_die "version must use semver x.y.z format"
}

function release_validate_sha256() {
    local sum="$1"
    local context="${2:-}"
    if [[ ! "$sum" =~ '^[0-9a-fA-F]{64}$' ]]; then
        if [[ -n "$context" ]]; then
            release_die "invalid sha256 in ${context}: ${sum}"
        fi
        release_die "invalid sha256: ${sum}"
    fi
}

function release_require_tap_repo() {
    local tap_dir="$1"
    local require_clean=0
    if [[ "${2:-}" == "--require-clean" ]]; then
        require_clean=1
    elif [[ -n "${2:-}" ]]; then
        release_die "unknown argument to release_require_tap_repo: $2"
    fi

    [[ -d "$tap_dir/.git" ]] || release_die "not a git checkout: $tap_dir"
    local tap_abs
    tap_abs="$(cd "$tap_dir" && pwd)"

    if (( require_clean )); then
        [[ -z "$(git -C "$tap_abs" status --porcelain --untracked-files=no)" ]] || release_die "the tap working tree is not clean: $tap_abs"
        git -C "$tap_abs" rev-parse --abbrev-ref '@{upstream}' >/dev/null 2>&1 || release_die "the tap branch has no upstream: push it once with git push -u origin HEAD"
    fi

    print -r -- "$tap_abs"
}

function release_require_bump_or_version() {
    local bump="$1"
    local version="$2"
    if [[ -n "$bump" && -n "$version" ]]; then
        release_die "use either --bump or --version, not both"
    fi
    if [[ -z "$bump" && -z "$version" ]]; then
        release_die "either --bump or --version is required"
    fi
}

# actool compiles the layered Liquid Glass icon (macOS 26+) into Assets.car and
# also emits a flat AppIcon.icns for older systems. CFBundleIconName selects the
# former, CFBundleIconFile the latter.
function release_compile_app_icon() {
    local resources_dir="$1"
    local optional=0
    if [[ "${2:-}" == "--optional" ]]; then
        optional=1
    elif [[ -n "${2:-}" ]]; then
        release_die "unknown argument to release_compile_app_icon: $2"
    fi

    if (( optional )); then
        if [[ ! -d "$RELEASE_ICON_SOURCE" ]] || ! command -v xcrun >/dev/null 2>&1; then
            return 1
        fi
    else
        [[ -d "$RELEASE_ICON_SOURCE" ]] || release_die "expected Icon Composer bundle not found at $RELEASE_ICON_SOURCE"
        release_require_command xcrun
    fi

    # Do not register an EXIT trap here; callers such as capture-screenshots.sh
    # install their own EXIT trap.
    local icon_temp_root
    icon_temp_root="$(mktemp -d "${TMPDIR:-/tmp}/fyluro-app-icon.XXXXXX")"
    local actool_status=0
    if (( optional )); then
        xcrun actool "$RELEASE_ICON_SOURCE" \
            --compile "$icon_temp_root" \
            --output-format human-readable-text \
            --notices --warnings --errors \
            --output-partial-info-plist "$icon_temp_root/partial.plist" \
            --app-icon "$RELEASE_ICON_NAME" \
            --include-all-app-icons \
            --enable-on-demand-resources NO \
            --development-region en \
            --target-device mac \
            --platform macosx \
            --minimum-deployment-target 26.0 >/dev/null 2>&1 || actool_status=$?
    else
        xcrun actool "$RELEASE_ICON_SOURCE" \
            --compile "$icon_temp_root" \
            --output-format human-readable-text \
            --notices --warnings --errors \
            --output-partial-info-plist "$icon_temp_root/partial.plist" \
            --app-icon "$RELEASE_ICON_NAME" \
            --include-all-app-icons \
            --enable-on-demand-resources NO \
            --development-region en \
            --target-device mac \
            --platform macosx \
            --minimum-deployment-target 26.0 >/dev/null || actool_status=$?
    fi

    if (( actool_status != 0 )); then
        rm -rf "$icon_temp_root"
        if (( optional )); then
            release_note "warning: could not compile AppIcon.icon; continuing without app icon."
            return 1
        fi
        release_die "actool failed to compile $RELEASE_ICON_SOURCE"
    fi

    local compiled
    for compiled in Assets.car "${RELEASE_ICON_NAME}.icns"; do
        if [[ ! -f "$icon_temp_root/$compiled" ]]; then
            if (( ! optional )); then
                rm -rf "$icon_temp_root"
                release_die "actool did not produce $compiled"
            fi
            continue
        fi
        cp "$icon_temp_root/$compiled" "$resources_dir/$compiled"
    done

    rm -rf "$icon_temp_root"
    return 0
}

function release_write_info_plist() {
    local plist_path="$1"
    local display_name="$2"
    local bundle_name="$3"
    local bundle_identifier="$4"
    local version="$5"
    shift 5

    local with_icon=0
    local with_usage_descriptions=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --with-icon)
                with_icon=1
                ;;
            --with-usage-descriptions)
                with_usage_descriptions=1
                ;;
            *)
                release_die "unknown argument to release_write_info_plist: $1"
                ;;
        esac
        shift
    done

    local icon_entries=""
    if (( with_icon )); then
        icon_entries=$'\n    <key>CFBundleIconFile</key>\n    <string>'"${RELEASE_ICON_NAME}"$'</string>\n    <key>CFBundleIconName</key>\n    <string>'"${RELEASE_ICON_NAME}"$'</string>'
    fi

    local usage_entries=""
    if (( with_usage_descriptions )); then
        usage_entries=$(cat <<'USAGE'

    <key>NSRemovableVolumesUsageDescription</key>
    <string>Fyluro reads media files from your camera cards and external drives without modifying them, and writes organized copies to your chosen destination.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Fyluro accesses your Desktop folder only when you select it as a source or destination for media imports.</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Fyluro accesses your Documents folder only when you select it as a source or destination for media imports.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>Fyluro accesses your Downloads folder only when you select it as a source or destination for media imports.</string>
    <key>NSNetworkVolumesUsageDescription</key>
    <string>Fyluro accesses network volumes only when you select one as a source or destination for media imports.</string>
USAGE
)
    fi

    cat > "$plist_path" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${display_name}</string>
    <key>CFBundleExecutable</key>
    <string>${RELEASE_LAUNCHER_EXECUTABLE}</string>
    <key>CFBundleIdentifier</key>
    <string>${bundle_identifier}</string>${icon_entries}
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${bundle_name}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${version}</string>
    <key>CFBundleVersion</key>
    <string>${version}</string>
    <key>LSMinimumSystemVersion</key>
    <string>${RELEASE_MINIMUM_MACOS}</string>
    <key>NSHighResolutionCapable</key>
    <true/>${usage_entries}
</dict>
</plist>
EOF
}

function release_read_version() {
    [[ -f "$RELEASE_VERSION_FILE" ]] || release_die "missing VERSION file at $RELEASE_VERSION_FILE"
    local version
    version="$(<"$RELEASE_VERSION_FILE")"
    version="${version//$'\n'/}"
    release_validate_version "$version"
    print -- "$version"
}

function release_write_version() {
    local version="$1"
    release_validate_version "$version"
    print -- "$version" > "$RELEASE_VERSION_FILE"
}

function release_bump_version() {
    local version="$1"
    local bump="$2"
    release_validate_version "$version"

    local -a parts
    parts=("${(@s:.:)version}")

    local -i major="${parts[1]}"
    local -i minor="${parts[2]}"
    local -i patch="${parts[3]}"

    case "$bump" in
        major)
            (( major += 1 ))
            minor=0
            patch=0
            ;;
        minor)
            (( minor += 1 ))
            patch=0
            ;;
        patch)
            (( patch += 1 ))
            ;;
        *)
            release_die "unsupported bump type: $bump"
            ;;
    esac

    print -- "${major}.${minor}.${patch}"
}

function release_release_tag() {
    local version="$1"
    release_validate_version "$version"
    print -- "v${version}"
}

function release_latest_tag() {
    git -C "$RELEASE_REPO_ROOT" describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true
}

function release_log_range() {
    local previous_tag="$1"
    if [[ -n "$previous_tag" ]]; then
        print -- "${previous_tag}..HEAD"
    else
        print -- "HEAD"
    fi
}

function release_require_clean_git() {
    local git_status
    git_status="$(git -C "$RELEASE_REPO_ROOT" status --short)"
    [[ -z "$git_status" ]] || release_die "git working tree must be clean before running the release flow"
}

function release_current_branch() {
    git -C "$RELEASE_REPO_ROOT" branch --show-current
}

function release_enable_swift_local_caches() {
    mkdir -p \
        "$RELEASE_SWIFT_HOME/Library/Caches/org.swift.swiftpm" \
        "$RELEASE_SWIFT_HOME/Library/org.swift.swiftpm/configuration" \
        "$RELEASE_SWIFT_HOME/Library/org.swift.swiftpm/security" \
        "$RELEASE_SWIFT_TMPDIR" \
        "$RELEASE_SWIFT_CLANG_CACHE" \
        "$RELEASE_SWIFT_PACKAGE_CACHE" \
        "$RELEASE_SWIFT_CONFIG_DIR" \
        "$RELEASE_SWIFT_SECURITY_DIR"

    export HOME="$RELEASE_SWIFT_HOME"
    export TMPDIR="$RELEASE_SWIFT_TMPDIR"
    export CLANG_MODULE_CACHE_PATH="$RELEASE_SWIFT_CLANG_CACHE"
    export SWIFTPM_CUSTOM_CACHE_PATH="$RELEASE_SWIFT_PACKAGE_CACHE"
    export SWIFTPM_ENABLE_PLUGINS=0
}

function release_ensure_source_card_fixtures() {
    release_require_command python3
    if [[ ! -d "$RELEASE_REPO_ROOT/Tests/TestingDirs/SD_CARD1" || ! -d "$RELEASE_REPO_ROOT/Tests/TestingDirs/SD_CARD2" ]]; then
        release_note "Source-card fixtures not found; generating synthetic fixtures..."
        python3 "$RELEASE_REPO_ROOT/scripts/build-e2e-fixtures.py" --synthetic --force
    fi
    release_note "Checking source-card fixtures..."
    if ! python3 "$RELEASE_REPO_ROOT/scripts/build-e2e-fixtures.py" --check; then
        release_die "fixture check failed; run python3 scripts/build-e2e-fixtures.py --synthetic --force (see Tests/e2e-ingest-matrix.md)"
    fi
}

function release_ensure_debug_fyluro_binary() {
    local label="${1:-E2E}"
    local binary="$RELEASE_REPO_ROOT/.build/debug/fyluro"
    if [[ "${FYLURO_SKIP_BUILD:-0}" != "1" || ! -x "$binary" ]]; then
        release_note "Building debug fyluro binary for ${label}..."
        (
            release_enable_swift_local_caches
            swift build --disable-sandbox --product fyluro >/dev/null
        )
    fi
    [[ -x "$binary" ]] || release_die "expected fyluro binary not found at $binary"
}

function release_zip_path() {
    local version="$1"
    release_validate_version "$version"
    print -- "$RELEASE_REPO_ROOT/dist/${RELEASE_APP_NAME}-${version}-macos-${RELEASE_ARCH}.zip"
}

function release_checksum_path() {
    local version="$1"
    release_validate_version "$version"
    print -- "$(release_zip_path "$version").sha256"
}

function release_app_bundle_path() {
    print -- "$RELEASE_REPO_ROOT/dist/${RELEASE_APP_NAME}.app"
}

function release_smoke_extract_final_json() {
    local output="$1"
    print -r -- "$output" | jq -s '.[-1]'
}

function release_smoke_assert_receipt_integrity() {
    local label="$1"
    local final_json="$2"
    local receipt_path=""

    receipt_path="$(print -r -- "$final_json" | jq -r '.receipt.path // empty')"
    [[ -n "$receipt_path" ]] || release_die "${label} did not expose a receipt path"
    [[ -f "$receipt_path" ]] || release_die "${label} receipt file missing at $receipt_path"

    # jq -s fails on any malformed NDJSON line, so this also proves the file parses.
    jq -e -s '
        length > 0
        and any(.[]; .event_type == "SESSION_STARTED")
        and any(.[]; .event_type == "SESSION_FINISHED")
        and (([.[] | select(.event_type == "SUMMARY")] | last) as $s | ($s != null and $s.data.verified_ok == true))
    ' "$receipt_path" >/dev/null || release_die "${label} receipt is not valid NDJSON with SESSION_STARTED, SESSION_FINISHED and SUMMARY.verified_ok=true"
}

function release_smoke_count_library_files() {
    local dest_path="$1"
    find "$dest_path" -type f ! -path "$dest_path/_ingest_receipts/*" ! -path "$dest_path/_ingest_staging/*" | wc -l | tr -d ' '
}

function release_smoke_assert_success_output() {
    local label="$1"
    local final_json="$2"

    [[ "$(print -r -- "$final_json" | jq -r '.status')" == "completed" ]] || release_die "${label} did not complete successfully"
    [[ "$(print -r -- "$final_json" | jq -r '.status_label')" == "VERIFIED" ]] || release_die "${label} did not report VERIFIED status"
    [[ "$(print -r -- "$final_json" | jq -r '.counts.errors')" == "0" ]] || release_die "${label} reported non-zero errors"
    release_smoke_assert_receipt_integrity "$label" "$final_json"
}

function release_smoke_write_source_manifest() {
    local source_path="$1"
    local output_path="$2"

    (
        cd "$source_path"
        find . -type f -print0 | sort -z | while IFS= read -r -d '' rel_path; do
            local normalized="${rel_path#./}"
            local mtime size hash
            mtime="$(stat -f '%m' "$normalized")"
            size="$(stat -f '%z' "$normalized")"
            hash="$(shasum -a 256 "$normalized" | awk '{print $1}')"
            printf '%s\t%s\t%s\t%s\n' "$normalized" "$size" "$mtime" "$hash"
        done
    ) > "$output_path"
}

function release_smoke_assert_source_immutable() {
    local label="$1"
    local before_manifest="$2"
    local after_manifest="$3"

    if ! diff -u "$before_manifest" "$after_manifest" >/dev/null; then
        release_die "${label} source fixture mutated during ingest"
    fi
}

function release_smoke_run_first_pass() {
    local label="$1"
    local binary="$2"
    local source_path="$3"
    local dest_path="$4"
    local expected_candidates="${5:-}"
    local expected_committed="${6:-}"
    local output=""

    release_note "Running ${label} first-pass ingest..."
    if ! output="$("$binary" --source "$source_path" --dest "$dest_path" --json)"; then
        release_die "${label} ingest command failed"
    fi

    local final_json=""
    final_json="$(release_smoke_extract_final_json "$output")"

    release_smoke_assert_success_output "${label} first pass" "$final_json"

    local candidates committed disk_count
    candidates="$(print -r -- "$final_json" | jq -r '.counts.candidates')"
    committed="$(print -r -- "$final_json" | jq -r '.counts.committed')"
    (( committed > 0 )) || release_die "${label} first pass committed no files"
    if [[ -n "$expected_candidates" ]]; then
        [[ "$candidates" == "$expected_candidates" ]] || release_die "${label} first pass expected $expected_candidates candidates, got $candidates"
    fi
    if [[ -n "$expected_committed" ]]; then
        [[ "$committed" == "$expected_committed" ]] || release_die "${label} first pass expected $expected_committed committed files, got $committed"
    fi
    disk_count="$(release_smoke_count_library_files "$dest_path")"
    [[ "$disk_count" == "$committed" ]] || release_die "${label} first pass reported $committed committed files but $disk_count exist on disk"
}

function release_smoke_run_duplicate_rerun() {
    local label="$1"
    local binary="$2"
    local source_path="$3"
    local dest_path="$4"
    local expected_candidates="${5:-}"
    local expected_duplicates="${6:-}"
    local output=""

    release_note "Running ${label} duplicate/rerun ingest..."
    if ! output="$("$binary" --source "$source_path" --dest "$dest_path" --json)"; then
        release_die "${label} duplicate/rerun command failed"
    fi

    local final_json=""
    final_json="$(release_smoke_extract_final_json "$output")"

    [[ "$(print -r -- "$final_json" | jq -r '.status')" == "completed" ]] || release_die "${label} duplicate/rerun did not complete successfully"
    [[ "$(print -r -- "$final_json" | jq -r '.counts.duplicate_not_copied')" != "0" ]] || release_die "${label} duplicate/rerun did not detect duplicates"
    [[ "$(print -r -- "$final_json" | jq -r '.idempotency.classification')" == "idempotent_rerun" ]] || release_die "${label} duplicate/rerun did not report idempotent_rerun"
    [[ "$(print -r -- "$final_json" | jq -r '.counts.errors')" == "0" ]] || release_die "${label} duplicate/rerun reported non-zero errors"
    [[ "$(print -r -- "$final_json" | jq -r '.counts.committed')" == "0" ]] || release_die "${label} duplicate/rerun committed new files"
    if [[ -n "$expected_candidates" ]]; then
        [[ "$(print -r -- "$final_json" | jq -r '.counts.candidates')" == "$expected_candidates" ]] || release_die "${label} duplicate/rerun candidate count differs from $expected_candidates"
    fi
    if [[ -n "$expected_duplicates" ]]; then
        [[ "$(print -r -- "$final_json" | jq -r '.counts.duplicate_not_copied')" == "$expected_duplicates" ]] || release_die "${label} duplicate/rerun expected $expected_duplicates duplicates"
        [[ "$(release_smoke_count_library_files "$dest_path")" == "$expected_duplicates" ]] || release_die "${label} duplicate/rerun changed the library file count"
    fi
    release_smoke_assert_receipt_integrity "${label} duplicate/rerun" "$final_json"
}

# Runs the full SD_CARD1/SD_CARD2 ingest-and-verify flow (first pass,
# duplicate rerun, source-immutability check) against the given fyluro
# CLI binary. Shared by release-smoke-test.sh (runs against the raw debug
# binary) and release-app-smoke-test.sh (runs against the actual packaged
# .app, relocated outside the repo) so both exercise identical assertions
# against whichever binary they're handed.
function release_smoke_run_ingest_fixture_suite() {
    local binary="$1"
    local temp_root="$2"

    release_ensure_source_card_fixtures

    local source_one="$RELEASE_REPO_ROOT/Tests/TestingDirs/SD_CARD1"
    local source_two="$RELEASE_REPO_ROOT/Tests/TestingDirs/SD_CARD2"

    [[ -d "$source_one" ]] || release_die "missing smoke source fixture: $source_one"
    [[ -d "$source_two" ]] || release_die "missing smoke source fixture: $source_two"
    [[ -x "$binary" ]] || release_die "expected fyluro binary not found at $binary"

    local dest_one="$temp_root/sd-card1-dest"
    local dest_two="$temp_root/sd-card2-dest"
    mkdir -p "$dest_one" "$dest_two"

    local source_one_before="$temp_root/source-one-before.tsv"
    local source_one_after="$temp_root/source-one-after.tsv"
    local source_two_before="$temp_root/source-two-before.tsv"
    local source_two_after="$temp_root/source-two-after.tsv"

    release_note "Capturing pre-run source manifests..."
    release_smoke_write_source_manifest "$source_one" "$source_one_before"
    release_smoke_write_source_manifest "$source_two" "$source_two_before"

    # SD_CARD2: 29 candidates plus 3 sidecars (SRT, WAV, XML) = 32 committed files.
    release_smoke_run_first_pass "SD_CARD1" "$binary" "$source_one" "$dest_one" 11 11
    release_smoke_run_duplicate_rerun "SD_CARD1" "$binary" "$source_one" "$dest_one" 11 11

    release_smoke_run_first_pass "SD_CARD2" "$binary" "$source_two" "$dest_two" 29 32
    release_smoke_run_duplicate_rerun "SD_CARD2" "$binary" "$source_two" "$dest_two" 29 32

    release_note "Capturing post-run source manifests..."
    release_smoke_write_source_manifest "$source_one" "$source_one_after"
    release_smoke_write_source_manifest "$source_two" "$source_two_after"

    release_smoke_assert_source_immutable "SD_CARD1" "$source_one_before" "$source_one_after"
    release_smoke_assert_source_immutable "SD_CARD2" "$source_two_before" "$source_two_after"
}

function release_verify_assets() {
    local version="$1"
    local zip_path checksum_path
    zip_path="$(release_zip_path "$version")"
    checksum_path="$(release_checksum_path "$version")"

    [[ -f "$zip_path" ]] || release_die "missing release archive: $zip_path"
    [[ -f "$checksum_path" ]] || release_die "missing release checksum: $checksum_path"
}

function release_emit_bullets() {
    local title="$1"
    shift

    (( $# == 0 )) && return

    print -- "### $title"
    print

    local item
    for item in "$@"; do
        print -- "- $item"
    done

    print
}

function release_render_changelog_section() {
    local version="$1"
    local previous_tag="$2"
    local range="$3"
    local release_date
    release_date="$(date +%F)"

    local -a added=()
    local -a fixed=()
    local -a changed=()
    local subject=""

    while IFS= read -r subject; do
        [[ -z "$subject" ]] && continue

        case "$subject" in
            feat:\ *|feat\(*\):\ *)
                added+=("${subject#*: }")
                ;;
            fix:\ *|fix\(*\):\ *)
                fixed+=("${subject#*: }")
                ;;
            *:\ *)
                changed+=("${subject#*: }")
                ;;
            *)
                changed+=("$subject")
                ;;
        esac
    done < <(git -C "$RELEASE_REPO_ROOT" log "$range" --no-merges --reverse --format='%s')

    if (( ${#added[@]} == 0 && ${#fixed[@]} == 0 && ${#changed[@]} == 0 )); then
        release_die "no commits found for release range: $range"
    fi

    print -- "## [$version] - $release_date"
    print

    if [[ -z "$previous_tag" ]]; then
        print -- "_Initial release from current repository history._"
        print
    fi

    release_emit_bullets "Added" "${added[@]}"
    release_emit_bullets "Fixed" "${fixed[@]}"
    release_emit_bullets "Changed" "${changed[@]}"
}

function release_insert_changelog_section() {
    local version="$1"
    local section="$2"

    [[ -f "$RELEASE_CHANGELOG_FILE" ]] || release_die "missing changelog at $RELEASE_CHANGELOG_FILE"

    if grep -Fq "## [$version] - " "$RELEASE_CHANGELOG_FILE"; then
        release_die "CHANGELOG.md already contains an entry for $version"
    fi

    if ! grep -Fq "$RELEASE_CHANGELOG_MARKER" "$RELEASE_CHANGELOG_FILE"; then
        release_die "CHANGELOG.md is missing release marker: $RELEASE_CHANGELOG_MARKER"
    fi

    local temp_file section_file
    temp_file="$(mktemp "${TMPDIR:-/tmp}/fyluro-changelog.XXXXXX")"
    section_file="$(mktemp "${TMPDIR:-/tmp}/fyluro-changelog-section.XXXXXX")"
    print -- "$section" > "$section_file"

    awk -v marker="$RELEASE_CHANGELOG_MARKER" -v section_file="$section_file" '
        $0 == marker {
            while ((getline line < section_file) > 0) {
                print line
            }
            close(section_file)
            print ""
            print marker
            next
        }
        { print }
    ' "$RELEASE_CHANGELOG_FILE" > "$temp_file"

    rm -f "$section_file"
    mv "$temp_file" "$RELEASE_CHANGELOG_FILE"
}

function release_write_notes_file() {
    local version="$1"
    local output_path="$2"
    local tag
    tag="$(release_release_tag "$version")"

    {
        print -- "# Release ${tag}"
        print
        awk -v version="$version" '
            BEGIN {
                capture = 0
                found = 0
            }
            index($0, "## [" version "] - ") == 1 {
                capture = 1
                found = 1
                next
            }
            capture && /^## \[/ {
                exit
            }
            capture {
                print
            }
            END {
                if (!found) {
                    exit 1
                }
            }
        ' "$RELEASE_CHANGELOG_FILE"
    } > "$output_path" || release_die "unable to extract release notes for $version from CHANGELOG.md"
}
