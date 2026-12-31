#!/bin/zsh

set -euo pipefail
zmodload zsh/datetime

source "$(cd "$(dirname "$0")" && pwd)/release-common.sh"

function usage() {
    cat <<'EOF'
Walk Fyluro-dev.app through core UI flows using System Events and verify on-disk outputs.

Usage:
  scripts/ui-walk.sh [--skip-build] [--card <SD_CARD1|SD_CARD2>] [--timeout <seconds>] [--keep-temp] [--quiet]
  scripts/ui-walk.sh -h

Options:
  --skip-build          Reuse existing dist/Fyluro-dev.app instead of rebuilding with --dev-hooks.
  --card <name>         Synthetic fixture card to copy into temp source (default: SD_CARD1).
                        Valid values: SD_CARD1, SD_CARD2.
  --timeout <seconds>   Positive integer timeout per wait/poll step (default: 30).
  --keep-temp           Keep the temp workspace after exit for inspection.
  --quiet               Suppress progress output. Print a compact PASS/FAIL summary and save logs to .tmp/ui-walk.log.
  -h, --help            Show this help.

Flow:
  setup -> Film Mode sheet (cancel, apply, turn off) -> Import -> Complete -> Settings

On-disk checks:
  - Untouched source card (I-1: paths, dirs, sizes, mtimes, SHA-256)
  - Dev state log transitions (launch_prepared, source_scan, film_mode, run_state)
  - NDJSON receipt in _ingest_receipts (I-5, I-6, I-9) and PDF receipt
  - Verified library files matching source SHA-256 (I-4, I-5, I-9) and empty staging

Prerequisites:
  - Run in a logged-in macOS desktop (window-server) session.
  - This script is excluded from default T1/T2 headless gates.
  - Enable the calling terminal or host app in:
    System Settings -> Privacy & Security -> System & App Protection Override
    (macOS 27+) or Accessibility (macOS 26 and earlier)
  - On macOS 27+, add dist/Fyluro-dev.app (com.thanosam.fyluro.dev) separately
    from Fyluro.app under System Settings -> Privacy & Security -> System & App
    Protection Override and set it to Always.
  - Allow controlling System Events in:
    System Settings -> Privacy & Security -> Automation
EOF
}

skip_build=0
card="SD_CARD1"
timeout_seconds=30
keep_temp=0
quiet=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-build)
            skip_build=1
            ;;
        --card)
            shift
            [[ $# -gt 0 ]] || release_die "--card requires a value (SD_CARD1 or SD_CARD2)"
            card="$1"
            ;;
        --timeout)
            shift
            [[ $# -gt 0 && "$1" == <-> && "$1" -ge 1 ]] || release_die "--timeout requires a positive integer"
            timeout_seconds="$1"
            ;;
        --keep-temp)
            keep_temp=1
            ;;
        --quiet)
            quiet=1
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

case "$card" in
    SD_CARD1|SD_CARD2)
        ;;
    *)
        release_die "invalid --card value '$card' (expected SD_CARD1 or SD_CARD2)"
        ;;
esac

release_require_command osascript
release_require_command python3
release_require_command open
release_require_command defaults
release_require_command ditto
if (( ! skip_build )); then
    release_require_command swift
fi

walk_start="$EPOCHREALTIME"
walk_log="$RELEASE_REPO_ROOT/.tmp/ui-walk.log"
mkdir -p "$(dirname "$walk_log")"
: > "$walk_log"

function permission_help_text() {
    cat <<'EOF'
Grant all required permissions and retry:
  1. Terminal/host app: System Settings -> Privacy & Security -> System & App Protection Override (macOS 27+) or Accessibility (macOS 26 and earlier)
  2. Fyluro-dev.app (macOS 27+): Add dist/Fyluro-dev.app (com.thanosam.fyluro.dev) separately from Fyluro.app under System & App Protection Override and set it to Always
  3. Automation: System Settings -> Privacy & Security -> Automation (allow System Events)
EOF
}

function log_note() {
    print -r -- "$*" >> "$walk_log"
    if (( ! quiet )); then
        release_note "$*"
    fi
}

function run_quietable() {
    local label="$1"
    shift
    print -r -- ">>> $label" >> "$walk_log"
    if (( ! quiet )); then
        "$@"
        return $?
    fi
    local step_output=""
    local step_rc=0
    step_output="$("$@" 2>&1)" || step_rc=$?
    if [[ -n "$step_output" ]]; then
        print -r -- "$step_output" >> "$walk_log"
    fi
    if (( step_rc != 0 )); then
        typeset -F 2 elapsed
        elapsed=$(( EPOCHREALTIME - walk_start ))
        print -r -- "FAIL [ui-walk:$card] $label (exit=$step_rc) in ${elapsed}s | log: .tmp/ui-walk.log" >&2
        if [[ -n "$step_output" ]]; then
            print -r -- "$step_output" | tail -n 60 >&2
        fi
        exit "$step_rc"
    fi
}

function run_ui_step() {
    local step_label="$1"
    local step_cmd="$2"
    local step_err="$temp_root/osascript-${step_cmd}.stderr"
    local step_rc=0

    log_note "$step_label"
    osascript "$ui_driver" "$step_cmd" "$timeout_seconds" >/dev/null 2>"$step_err" || step_rc=$?
    if [[ -s "$step_err" ]]; then
        cat "$step_err" >> "$walk_log"
    fi
    if (( step_rc != 0 )); then
        print -r -- "error: UI step '$step_cmd' failed (exit $step_rc):" >&2
        if [[ -s "$step_err" ]]; then
            cat "$step_err" >&2
        fi
        if grep -Eqi '(-25211|-1743|assistive access|not authorized)' "$step_err"; then
            permission_help_text >&2
        fi
        exit "$step_rc"
    fi
}

# Preflight System Events access before building or launching the app.
# UI elements enabled can report true even when assistive access is denied (-25211),
# so probe window count on a foreground process to fail immediately.
preflight_output=""
preflight_status=0
preflight_output="$(osascript 2>&1 <<'APPLESCRIPT'
tell application "System Events"
    if not (UI elements enabled) then
        return "UI_ELEMENTS_DISABLED"
    end if
    set targetProcs to (every application process whose frontmost is true)
    if (count of targetProcs) is 0 then
        set targetProcs to (every application process whose background only is false)
    end if
    if (count of targetProcs) is 0 then
        error "No foreground application process found for System Events window-count probe"
    end if
    set winCount to count of windows of (item 1 of targetProcs)
    return "OK:" & (winCount as text)
end tell
APPLESCRIPT
)" || preflight_status=$?
print -r -- "Preflight (exit=$preflight_status): $preflight_output" >> "$walk_log"
if (( preflight_status != 0 )); then
    release_die "System Events preflight failed (exit $preflight_status): $preflight_output
Run in a logged-in macOS desktop session.
$(permission_help_text)"
fi
if [[ "$preflight_output" == "UI_ELEMENTS_DISABLED" ]]; then
    release_die "UI scripting is disabled (UI elements enabled returned false).
$(permission_help_text)"
fi
if [[ "$preflight_output" != OK:* ]]; then
    release_die "System Events preflight returned unexpected output: '$preflight_output'.
$(permission_help_text)"
fi

run_quietable "Checking source-card fixtures" release_ensure_source_card_fixtures

app_bundle="$RELEASE_REPO_ROOT/dist/Fyluro-dev.app"
launcher_executable="fyluro-launcher"
bundle_identifier="com.thanosam.fyluro.dev"
launcher_binary_in_bundle="$app_bundle/Contents/MacOS/$launcher_executable"

if (( ! skip_build )); then
    log_note "Building Fyluro-dev.app with --dev-hooks..."
    run_quietable "Building Fyluro-dev.app" "$RELEASE_REPO_ROOT/scripts/run-dev-app.sh" --dev-hooks --build-only
fi

if [[ ! -x "$launcher_binary_in_bundle" ]]; then
    release_die "launcher binary not found at $launcher_binary_in_bundle (run without --skip-build)"
fi

temp_root="$(mktemp -d "${TMPDIR:-/tmp}/fyluro-ui-walk.XXXXXX")"
temp_root="$(cd "$temp_root" && pwd -P)"
source_dir="$temp_root/source/$card"
dest_dir="$temp_root/destination"
state_log="$temp_root/dev-state.ndjson"
camera_catalog="$temp_root/no-camera-catalog.json"
source_snapshot="$temp_root/source-before.json"
ui_driver="$temp_root/ui_driver.applescript"
defaults_suite="com.thanosam.fyluro.ui-walk.$$.$(date +%s)"
app_started=0

function quit_dev_app() {
    osascript -e "tell application id \"$bundle_identifier\" to quit" >/dev/null 2>&1 || true
    local -i i=0
    while (( i < 20 )); do
        if ! pgrep -f "$launcher_binary_in_bundle" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.2
        (( i += 1 ))
    done
    pkill -f "$launcher_binary_in_bundle" >/dev/null 2>&1 || true
    sleep 0.5
    if pgrep -f "$launcher_binary_in_bundle" >/dev/null 2>&1; then
        pkill -9 -f "$launcher_binary_in_bundle" >/dev/null 2>&1 || true
    fi
}

function cleanup() {
    local exit_status=$?
    if (( app_started )); then
        quit_dev_app
    fi
    defaults delete "$defaults_suite" >/dev/null 2>&1 || true
    if (( exit_status != 0 )) && [[ -f "$state_log" ]]; then
        {
            echo "--- dev state log ($state_log) ---"
            cat "$state_log" || true
            echo "--- end dev state log ---"
        } >> "$walk_log"
        echo "--- dev state log ($state_log) ---" >&2
        cat "$state_log" >&2 || true
        echo "--- end dev state log ---" >&2
    fi
    if (( exit_status != 0 && quiet )); then
        typeset -F 2 elapsed
        elapsed=$(( EPOCHREALTIME - walk_start ))
        print -r -- "FAIL [ui-walk:$card] exit=$exit_status in ${elapsed}s | log: .tmp/ui-walk.log" >&2
    fi
    if (( keep_temp )); then
        echo "Kept temp workspace: $temp_root" >&2
    else
        rm -rf "$temp_root"
    fi
}

trap cleanup EXIT

mkdir -p "$temp_root/source" "$dest_dir"
/usr/bin/ditto "$RELEASE_REPO_ROOT/Tests/TestingDirs/$card" "$source_dir"

log_note "Capturing pre-launch source snapshot for $card..."
python3 - "$source_dir" "$source_snapshot" <<'PY'
import hashlib
import json
import os
import sys
from pathlib import Path

source_root = Path(sys.argv[1]).resolve()
output_path = Path(sys.argv[2])

dirs = []
files = {}

for dirpath, dirnames, filenames in os.walk(source_root):
    dirnames.sort()
    filenames.sort()
    rel_dir = Path(dirpath).resolve().relative_to(source_root).as_posix()
    if rel_dir != ".":
        dirs.append(rel_dir)
    for name in filenames:
        full_path = Path(dirpath) / name
        rel_path = full_path.resolve().relative_to(source_root).as_posix()
        st = full_path.stat()
        h = hashlib.sha256()
        with full_path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(65536), b""):
                h.update(chunk)
        files[rel_path] = {
            "size": st.st_size,
            "mtime_ns": st.st_mtime_ns,
            "sha256": h.hexdigest(),
        }

payload = {"dirs": sorted(dirs), "files": files}
output_path.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")
PY

cat > "$ui_driver" <<'APPLESCRIPT'
property kBundleID : "com.thanosam.fyluro.dev"
property kMainWindowID : "com.thanosam.fyluro.mainWindow"

on run argv
    if (count of argv) < 2 then
        error "usage: ui_driver.applescript <command> <timeout_seconds>"
    end if
    set cmd to item 1 of argv
    set timeoutSec to (item 2 of argv) as integer

    if cmd is "verify_setup" then
        my verifySetup(timeoutSec)
    else if cmd is "walk_film_mode" then
        my walkFilmMode(timeoutSec)
    else if cmd is "start_import" then
        my startImport(timeoutSec)
    else if cmd is "verify_complete" then
        my verifyComplete(timeoutSec)
    else if cmd is "walk_settings" then
        my walkSettings(timeoutSec)
    else
        error "unknown ui_driver command: " & cmd
    end if
    return
end run

on rethrowIfPermissionError(errMsg, errNum)
    -- Only propagate assistive-access (-25211) and automation (-1743) errors;
    -- transient lookup errors like -1719 can happen while polling windows/sheets.
    if errNum is -25211 or errNum is -1743 then
        error errMsg number errNum
    end if
end rethrowIfPermissionError

on appProcess(timeoutSec)
    set deadline to (current date) + timeoutSec
    repeat
        tell application "System Events"
            set procs to (every application process whose bundle identifier is kBundleID)
            if (count of procs) > 0 then
                return item 1 of procs
            end if
        end tell
        if (current date) > deadline then
            error "Timed out waiting for process " & kBundleID
        end if
        delay 0.2
    end repeat
end appProcess

on activateApp(proc)
    tell application id kBundleID to activate
    tell application "System Events"
        set frontmost of proc to true
    end tell
end activateApp

on getAXIdentifier(el)
    tell application "System Events"
        try
            set val to value of attribute "AXIdentifier" of el
            if val is missing value then
                return ""
            end if
            return val as text
        on error errMsg number errNum
            my rethrowIfPermissionError(errMsg, errNum)
            return ""
        end try
    end tell
end getAXIdentifier

on findMainWindow(proc, timeoutSec)
    set deadline to (current date) + timeoutSec
    repeat
        tell application "System Events"
            try
                set wins to every window of proc
                if (count of wins) > 0 then
                    repeat with w in wins
                        if my getAXIdentifier(w) is kMainWindowID then
                            return w
                        end if
                    end repeat
                    return item 1 of wins
                end if
            on error errMsg number errNum
                my rethrowIfPermissionError(errMsg, errNum)
            end try
        end tell
        if (current date) > deadline then
            error "Timed out waiting for main window of " & kBundleID
        end if
        delay 0.2
    end repeat
end findMainWindow

on findSettingsWindow(proc, timeoutSec)
    set deadline to (current date) + timeoutSec
    repeat
        tell application "System Events"
            try
                set wins to every window of proc
                repeat with w in wins
                    if my getAXIdentifier(w) is not kMainWindowID then
                        return w
                    end if
                end repeat
            on error errMsg number errNum
                my rethrowIfPermissionError(errMsg, errNum)
            end try
        end tell
        if (current date) > deadline then
            return missing value
        end if
        delay 0.2
    end repeat
end findSettingsWindow

on findElementByID(containerEl, targetID)
    tell application "System Events"
        try
            set allEls to entire contents of containerEl
        on error errMsg number errNum
            my rethrowIfPermissionError(errMsg, errNum)
            return missing value
        end try
        repeat with el in allEls
            if my getAXIdentifier(el) is targetID then
                return el
            end if
        end repeat
    end tell
    return missing value
end findElementByID

on waitForElementInContainer(containerEl, targetID, timeoutSec)
    set deadline to (current date) + timeoutSec
    repeat
        set found to my findElementByID(containerEl, targetID)
        if found is not missing value then
            return found
        end if
        if (current date) > deadline then
            error "Timed out waiting for element with AXIdentifier: " & targetID
        end if
        delay 0.2
    end repeat
end waitForElementInContainer

on waitForElementInWindow(proc, winKind, targetID, timeoutSec)
    set deadline to (current date) + timeoutSec
    repeat
        set targetWin to missing value
        if winKind is "main" then
            set targetWin to my findMainWindow(proc, 2)
        else if winKind is "sheet" then
            set mainWin to my findMainWindow(proc, 2)
            tell application "System Events"
                try
                    if (count of sheets of mainWin) > 0 then
                        set targetWin to sheet 1 of mainWin
                    end if
                on error errMsg number errNum
                    my rethrowIfPermissionError(errMsg, errNum)
                end try
            end tell
        else if winKind is "settings" then
            set targetWin to my findSettingsWindow(proc, 1)
        end if
        if targetWin is not missing value then
            set found to my findElementByID(targetWin, targetID)
            if found is not missing value then
                return found
            end if
        end if
        if (current date) > deadline then
            error "Timed out waiting for " & targetID & " in " & winKind
        end if
        delay 0.2
    end repeat
end waitForElementInWindow

on waitForSheet(mainWin, timeoutSec)
    set deadline to (current date) + timeoutSec
    repeat
        tell application "System Events"
            try
                if (count of sheets of mainWin) > 0 then
                    return sheet 1 of mainWin
                end if
            on error errMsg number errNum
                my rethrowIfPermissionError(errMsg, errNum)
            end try
        end tell
        if (current date) > deadline then
            error "Timed out waiting for Film Mode sheet to open"
        end if
        delay 0.2
    end repeat
end waitForSheet

on waitForSheetClosed(mainWin, timeoutSec)
    set deadline to (current date) + timeoutSec
    repeat
        tell application "System Events"
            try
                if (count of sheets of mainWin) is 0 then
                    return true
                end if
            on error errMsg number errNum
                my rethrowIfPermissionError(errMsg, errNum)
                return true
            end try
        end tell
        if (current date) > deadline then
            error "Timed out waiting for Film Mode sheet to close"
        end if
        delay 0.2
    end repeat
end waitForSheetClosed

on resolveRoleElement(el, desiredRole)
    tell application "System Events"
        try
            if (role of el as text) is desiredRole then
                return el
            end if
        end try
        try
            set allEls to entire contents of el
            repeat with childEl in allEls
                try
                    if (role of childEl as text) is desiredRole then
                        return childEl
                    end if
                end try
            end repeat
        end try
    end tell
    return el
end resolveRoleElement

on isElementEnabled(el)
    tell application "System Events"
        try
            set val to value of attribute "AXEnabled" of el
            if val is missing value then
                return true
            end if
            return (val as boolean)
        on error
            return false
        end try
    end tell
end isElementEnabled

on waitForElementEnabled(proc, winKind, targetID, expectedState, timeoutSec)
    set deadline to (current date) + timeoutSec
    repeat
        set el to my waitForElementInWindow(proc, winKind, targetID, 2)
        if my isElementEnabled(el) is expectedState then
            return el
        end if
        if (current date) > deadline then
            error "Timed out waiting for " & targetID & " AXEnabled=" & (expectedState as text)
        end if
        delay 0.2
    end repeat
end waitForElementEnabled

on pressElement(el)
    tell application "System Events"
        try
            perform action "AXPress" of el
        on error
            click el
        end try
    end tell
end pressElement

on setTextFieldValue(proc, fieldEl, newText)
    set targetField to my resolveRoleElement(fieldEl, "AXTextField")
    repeat with attempt from 1 to 2
        my activateApp(proc)
        tell application "System Events"
            try
                set focused of targetField to true
            end try
            try
                click targetField
            end try
            delay 0.1
            keystroke "a" using command down
            delay 0.05
            keystroke newText
            delay 0.15
            try
                set currentVal to value of targetField
                if currentVal is not missing value and (currentVal as text) is newText then
                    return true
                end if
            on error
                if attempt is 2 then
                    return true
                end if
            end try
        end tell
    end repeat
    error "Failed to set text field value to '" & newText & "'"
end setTextFieldValue

on selectPopUpItemByIndex(popUpEl, itemIndex)
    set targetPopUp to my resolveRoleElement(popUpEl, "AXPopUpButton")
    tell application "System Events"
        try
            click targetPopUp
        on error
            perform action "AXPress" of targetPopUp
        end try
        set waited to 0
        repeat while (count of menus of targetPopUp) is 0
            delay 0.1
            set waited to waited + 1
            if waited > 30 then
                error "Timed out waiting for popup menu to open"
            end if
        end repeat
        click menu item itemIndex of menu 1 of targetPopUp
        delay 0.15
    end tell
end selectPopUpItemByIndex

on closeWindow(proc, w)
    tell application "System Events"
        try
            set closeBtn to first button of w whose subrole is "AXCloseButton"
            click closeBtn
            return true
        end try
        my activateApp(proc)
        keystroke "w" using command down
    end tell
end closeWindow

on verifySetup(timeoutSec)
    set proc to my appProcess(timeoutSec)
    my activateApp(proc)
    set mainWin to my findMainWindow(proc, timeoutSec)
    my waitForElementEnabled(proc, "main", "fyluro.setup.import", true, timeoutSec)
    my waitForElementInContainer(mainWin, "fyluro.setup.chooseSource", timeoutSec)
    my waitForElementInContainer(mainWin, "fyluro.setup.chooseDestination", timeoutSec)
    my waitForElementInContainer(mainWin, "fyluro.setup.filmModeOpen", timeoutSec)
end verifySetup

on walkFilmMode(timeoutSec)
    set proc to my appProcess(timeoutSec)
    my activateApp(proc)
    set mainWin to my findMainWindow(proc, timeoutSec)

    -- Open Film Mode sheet and verify empty Apply is disabled, then cancel.
    set openBtn to my waitForElementInWindow(proc, "main", "fyluro.setup.filmModeOpen", timeoutSec)
    my pressElement(openBtn)
    set fmSheet to my waitForSheet(mainWin, timeoutSec)

    my waitForElementInContainer(fmSheet, "fyluro.filmMode.month", timeoutSec)
    my waitForElementInContainer(fmSheet, "fyluro.filmMode.year", timeoutSec)
    my waitForElementInContainer(fmSheet, "fyluro.filmMode.camera", timeoutSec)
    set cancelBtn to my waitForElementInContainer(fmSheet, "fyluro.filmMode.cancel", timeoutSec)
    set applyBtn to my waitForElementInContainer(fmSheet, "fyluro.filmMode.apply", timeoutSec)
    if my isElementEnabled(applyBtn) is true then
        error "Expected fyluro.filmMode.apply to be disabled before entering required fields"
    end if
    my pressElement(cancelBtn)
    my waitForSheetClosed(mainWin, timeoutSec)

    -- Reopen Film Mode sheet, fill required fields, and apply.
    set openBtn to my waitForElementInWindow(proc, "main", "fyluro.setup.filmModeOpen", timeoutSec)
    my pressElement(openBtn)
    set fmSheet to my waitForSheet(mainWin, timeoutSec)

    set monthPopUp to my waitForElementInContainer(fmSheet, "fyluro.filmMode.month", timeoutSec)
    my selectPopUpItemByIndex(monthPopUp, 2)

    set yearField to my waitForElementInContainer(fmSheet, "fyluro.filmMode.year", timeoutSec)
    my setTextFieldValue(proc, yearField, "1998")

    set cameraField to my waitForElementInContainer(fmSheet, "fyluro.filmMode.camera", timeoutSec)
    my setTextFieldValue(proc, cameraField, "Pentax K1000")

    set applyBtn to my waitForElementEnabled(proc, "sheet", "fyluro.filmMode.apply", true, timeoutSec)
    my pressElement(applyBtn)
    my waitForSheetClosed(mainWin, timeoutSec)

    -- Verify Film Mode summary controls appear, then turn Film Mode off before import.
    my waitForElementInWindow(proc, "main", "fyluro.setup.filmModeEdit", timeoutSec)
    set turnOffBtn to my waitForElementInWindow(proc, "main", "fyluro.setup.filmModeTurnOff", timeoutSec)
    my pressElement(turnOffBtn)
    my waitForElementInWindow(proc, "main", "fyluro.setup.filmModeOpen", timeoutSec)
end walkFilmMode

on startImport(timeoutSec)
    set proc to my appProcess(timeoutSec)
    my activateApp(proc)
    set importBtn to my waitForElementEnabled(proc, "main", "fyluro.setup.import", true, timeoutSec)
    my pressElement(importBtn)
end startImport

on verifyComplete(timeoutSec)
    set proc to my appProcess(timeoutSec)
    my activateApp(proc)
    set mainWin to my findMainWindow(proc, timeoutSec)
    my waitForElementEnabled(proc, "main", "fyluro.complete.showReceipt", true, timeoutSec)
    my waitForElementInContainer(mainWin, "fyluro.complete.showInFinder", timeoutSec)
    my waitForElementInContainer(mainWin, "fyluro.complete.importAnotherCard", timeoutSec)
end verifyComplete

on openSettingsWindow(proc, timeoutSec)
    my activateApp(proc)
    tell application "System Events"
        keystroke "," using command down
    end tell
    set settingsWin to my findSettingsWindow(proc, 2)
    if settingsWin is not missing value then
        return settingsWin
    end if

    -- Fallback: open Settings from the application menu.
    tell application "System Events"
        try
            set appMenu to menu 1 of menu bar item 2 of menu bar 1 of proc
            repeat with candidateName in {"Settings…", "Settings...", "Preferences…", "Preferences..."}
                if exists menu item (candidateName as text) of appMenu then
                    click menu item (candidateName as text) of appMenu
                    exit repeat
                end if
            end repeat
        end try
    end tell
    set settingsWin to my findSettingsWindow(proc, timeoutSec)
    if settingsWin is missing value then
        error "Timed out waiting for Settings window to open"
    end if
    return settingsWin
end openSettingsWindow

on findCameraLabelsTab(settingsWin)
    set byID to my findElementByID(settingsWin, "fyluro.settings.tab.cameraLabels")
    if byID is not missing value then
        return byID
    end if
    tell application "System Events"
        try
            set allEls to entire contents of settingsWin
        on error errMsg number errNum
            my rethrowIfPermissionError(errMsg, errNum)
            return missing value
        end try
        repeat with el in allEls
            set matched to false
            try
                if (title of el as text) is "Camera Labels" then
                    set matched to true
                end if
            end try
            if not matched then
                try
                    if (name of el as text) is "Camera Labels" then
                        set matched to true
                    end if
                end try
            end if
            if not matched then
                try
                    if (description of el as text) is "Camera Labels" then
                        set matched to true
                    end if
                end try
            end if
            if matched then
                return el
            end if
        end repeat
    end tell
    return missing value
end findCameraLabelsTab

on walkSettings(timeoutSec)
    set proc to my appProcess(timeoutSec)
    set settingsWin to my openSettingsWindow(proc, timeoutSec)

    -- Paths tab checks.
    my waitForElementInContainer(settingsWin, "fyluro.settings.paths.presetPicker", timeoutSec)
    set quickDayBtn to my waitForElementInContainer(settingsWin, "fyluro.settings.paths.quickYearMonthDay", timeoutSec)
    set addSegmentBtn to my waitForElementInContainer(settingsWin, "fyluro.settings.paths.addSegment", timeoutSec)
    set resetBtn to my waitForElementInContainer(settingsWin, "fyluro.settings.paths.reset", timeoutSec)
    set applyBtn to my waitForElementInContainer(settingsWin, "fyluro.settings.paths.apply", timeoutSec)

    if my isElementEnabled(applyBtn) is true then
        error "Expected fyluro.settings.paths.apply to be disabled before making changes"
    end if

    my pressElement(addSegmentBtn)
    my pressElement(quickDayBtn)
    my waitForElementEnabled(proc, "settings", "fyluro.settings.paths.apply", true, timeoutSec)

    my pressElement(resetBtn)
    my waitForElementEnabled(proc, "settings", "fyluro.settings.paths.apply", false, timeoutSec)

    -- Switch to Camera Labels tab.
    set camTab to my findCameraLabelsTab(settingsWin)
    if camTab is missing value then
        error "Could not locate Camera Labels tab in Settings window"
    end if
    my pressElement(camTab)
    my waitForElementInWindow(proc, "settings", "fyluro.settings.cameraLabels.enabled", timeoutSec)

    -- Close Settings window and wait for it to disappear.
    my closeWindow(proc, settingsWin)
    set deadline to (current date) + timeoutSec
    repeat
        if my findSettingsWindow(proc, 1) is missing value then
            exit repeat
        end if
        if (current date) > deadline then
            error "Timed out waiting for Settings window to close"
        end if
        delay 0.2
    end repeat
end walkSettings
APPLESCRIPT

# Ensure no stale instance or defaults domain interferes with this run.
quit_dev_app
defaults delete "$defaults_suite" >/dev/null 2>&1 || true

log_note "Launching Fyluro-dev.app with isolated fixture paths..."
app_started=1
open \
    --env "FYLURO_DEV_SOURCE=$source_dir" \
    --env "FYLURO_DEV_DESTINATION=$dest_dir" \
    --env "FYLURO_DEV_DEFAULTS_SUITE=$defaults_suite" \
    --env "FYLURO_DEV_STATE_LOG=$state_log" \
    --env "FYLURO_CAMERA_CATALOG_PATH=$camera_catalog" \
    "$app_bundle"

log_note "Waiting for launch_prepared and source_scan ready events..."
python3 - "$state_log" "$timeout_seconds" "$skip_build" <<'PY'
import json
import sys
import time
from pathlib import Path

log_path = Path(sys.argv[1])
timeout_sec = int(sys.argv[2])
skip_build = sys.argv[3] == "1"

deadline = time.monotonic() + timeout_sec
launch_ready = False
scan_ready = False

while time.monotonic() < deadline:
    if log_path.is_file():
        for raw in log_path.read_text(encoding="utf-8", errors="replace").splitlines():
            raw = raw.strip()
            if not raw:
                continue
            try:
                ev = json.loads(raw)
            except json.JSONDecodeError:
                continue
            kind = ev.get("event")
            if kind == "launch_prepared" and ev.get("ui_state") == "ready":
                launch_ready = True
            elif kind == "source_scan":
                if ev.get("state") == "ready":
                    scan_ready = True
                elif ev.get("state") == "failed":
                    print(f"error: source scan failed: {ev.get('reason', 'unknown')}", file=sys.stderr)
                    sys.exit(1)
    if launch_ready and scan_ready:
        sys.exit(0)
    time.sleep(0.2)

if not launch_ready:
    hint = " (check that dist/Fyluro-dev.app was built with --dev-hooks)" if skip_build else ""
    print(f"error: timed out waiting for launch_prepared event in {log_path}{hint}", file=sys.stderr)
else:
    print(f"error: timed out waiting for source_scan=ready event in {log_path}", file=sys.stderr)
sys.exit(1)
PY

run_ui_step "Step 1/5: Verifying setup screen..." verify_setup

run_ui_step "Step 2/5: Walking Film Mode sheet (cancel, apply, turn off)..." walk_film_mode

run_ui_step "Step 3/5: Starting import..." start_import

log_note "Waiting for import completion..."
python3 - "$state_log" "$timeout_seconds" <<'PY'
import json
import sys
import time
from pathlib import Path

log_path = Path(sys.argv[1])
timeout_sec = int(sys.argv[2])
deadline = time.monotonic() + timeout_sec

while time.monotonic() < deadline:
    if log_path.is_file():
        for raw in log_path.read_text(encoding="utf-8", errors="replace").splitlines():
            raw = raw.strip()
            if not raw:
                continue
            try:
                ev = json.loads(raw)
            except json.JSONDecodeError:
                continue
            if ev.get("event") == "run_state":
                rs = ev.get("run_state")
                if rs == "succeeded":
                    sys.exit(0)
                if rs in ("failed", "stopped_by_user", "succeeded_idempotent"):
                    print(f"error: unexpected terminal run_state: {rs}", file=sys.stderr)
                    sys.exit(1)
    time.sleep(0.2)

print(f"error: timed out waiting for run_state=succeeded in {log_path}", file=sys.stderr)
sys.exit(1)
PY

run_ui_step "Step 4/5: Verifying Complete screen..." verify_complete

run_ui_step "Step 5/5: Walking Settings (Paths and Camera Labels)..." walk_settings

log_note "Quitting Fyluro-dev.app before on-disk verification..."
quit_dev_app
app_started=0

log_note "Verifying source card (I-1), dev state log, NDJSON receipt, PDF, and library files..."
verify_output="$(python3 - "$source_dir" "$dest_dir" "$source_snapshot" "$state_log" <<'PY'
import hashlib
import json
import os
import sys
from pathlib import Path

source_root = Path(sys.argv[1]).resolve()
dest_root = Path(sys.argv[2]).resolve()
snapshot_path = Path(sys.argv[3])
state_log_path = Path(sys.argv[4])

def fail(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    sys.exit(1)

def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()

def snapshot_tree(root: Path) -> dict:
    dirs = []
    files = {}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        filenames.sort()
        rel_dir = Path(dirpath).resolve().relative_to(root).as_posix()
        if rel_dir != ".":
            dirs.append(rel_dir)
        for name in filenames:
            full_path = Path(dirpath) / name
            rel_path = full_path.resolve().relative_to(root).as_posix()
            st = full_path.stat()
            files[rel_path] = {
                "size": st.st_size,
                "mtime_ns": st.st_mtime_ns,
                "sha256": sha256_file(full_path),
            }
    return {"dirs": sorted(dirs), "files": files}

# 1. Verify source card is untouched (I-1).
before = json.loads(snapshot_path.read_text(encoding="utf-8"))
after = snapshot_tree(source_root)
if before != after:
    fail("source card changed during UI walk (I-1 violation)")

source_files = before["files"]
expected_count = len(source_files)
if expected_count == 0:
    fail("source snapshot contained zero files")

# 2. Verify dev state log transitions.
if not state_log_path.is_file():
    fail(f"missing dev state log: {state_log_path}")

state_events = []
for line_no, raw in enumerate(state_log_path.read_text(encoding="utf-8").splitlines(), start=1):
    raw = raw.strip()
    if not raw:
        continue
    try:
        state_events.append(json.loads(raw))
    except json.JSONDecodeError as exc:
        fail(f"invalid JSON in state log line {line_no}: {exc}")

launch_events = [
    ev for ev in state_events
    if ev.get("event") == "launch_prepared"
    and ev.get("ui_state") == "ready"
    and Path(ev.get("source_path", "")).resolve() == source_root
    and Path(ev.get("destination_path", "")).resolve() == dest_root
]
if not launch_events:
    fail("state log missing launch_prepared event with expected source/destination and ui_state=ready")

if not any(ev.get("event") == "source_scan" and ev.get("state") == "ready" for ev in state_events):
    fail("state log missing source_scan state=ready event")

film_states = [ev.get("state") for ev in state_events if ev.get("event") == "film_mode"]
enabled_idx = next((i for i, s in enumerate(film_states) if s == "enabled"), None)
disabled_after = enabled_idx is not None and any(s == "disabled" for s in film_states[enabled_idx + 1:])
if not disabled_after:
    fail(f"state log film_mode transitions did not show enabled -> disabled: {film_states}")

run_events = [ev for ev in state_events if ev.get("event") == "run_state"]
running_idx = next((i for i, ev in enumerate(run_events) if ev.get("run_state") == "running"), None)
succeeded_ev = None
if running_idx is not None:
    succeeded_ev = next((ev for ev in run_events[running_idx + 1:] if ev.get("run_state") == "succeeded"), None)
if succeeded_ev is None:
    fail(f"state log run_state transitions did not show running -> succeeded: {[ev.get('run_state') for ev in run_events]}")

receipt_path_str = succeeded_ev.get("receipt_path", "")
if not receipt_path_str:
    fail("succeeded run_state event missing receipt_path")

# 3. Verify NDJSON receipt (I-5, I-6, I-9).
receipts_root = (dest_root / "_ingest_receipts").resolve()
staging_root = (dest_root / "_ingest_staging").resolve()
receipt_path = Path(receipt_path_str).resolve()
if not receipt_path.is_file():
    fail(f"receipt file does not exist: {receipt_path}")
try:
    receipt_path.relative_to(receipts_root)
except ValueError:
    fail(f"receipt file is outside _ingest_receipts: {receipt_path}")

receipt_events = []
for line_no, raw in enumerate(receipt_path.read_text(encoding="utf-8").splitlines(), start=1):
    raw = raw.strip()
    if not raw:
        continue
    try:
        receipt_events.append(json.loads(raw))
    except json.JSONDecodeError as exc:
        fail(f"invalid JSON in receipt line {line_no}: {exc}")

if not any(ev.get("event_type") == "SESSION_STARTED" for ev in receipt_events):
    fail("receipt missing SESSION_STARTED event")

error_events = [ev for ev in receipt_events if ev.get("event_type") == "ERROR"]
if error_events:
    fail(f"receipt recorded {len(error_events)} ERROR event(s): {error_events[0]}")

finished_events = [ev for ev in receipt_events if ev.get("event_type") == "SESSION_FINISHED"]
if not finished_events:
    fail("receipt missing SESSION_FINISHED event")

finished = finished_events[-1].get("data", {})
if finished.get("status") != "completed":
    fail(f"SESSION_FINISHED status is {finished.get('status')!r}, expected 'completed'")
if finished.get("dry_run") is not False:
    fail(f"SESSION_FINISHED dry_run is {finished.get('dry_run')!r}, expected False")
if finished.get("error_count") != 0:
    fail(f"SESSION_FINISHED error_count is {finished.get('error_count')!r}, expected 0")
if finished.get("receipt_sink") != "destination":
    fail(f"SESSION_FINISHED receipt_sink is {finished.get('receipt_sink')!r}, expected 'destination'")
if finished.get("candidate_count") != expected_count:
    fail(f"SESSION_FINISHED candidate_count is {finished.get('candidate_count')!r}, expected {expected_count}")

verify_completed_events = [ev for ev in receipt_events if ev.get("event_type") == "VERIFY_COMPLETED"]
if len(verify_completed_events) != 1:
    fail(f"VERIFY_COMPLETED count is {len(verify_completed_events)}, expected 1")
if verify_completed_events[0].get("data", {}).get("verified_count") != expected_count:
    fail(f"VERIFY_COMPLETED verified_count is {verify_completed_events[0].get('data', {}).get('verified_count')}, expected {expected_count}")

committed_events = [
    ev for ev in receipt_events
    if ev.get("event_type") == "FILE_COMMITTED" and ev.get("data", {}).get("verified") is True
]
if len(committed_events) != expected_count:
    fail(f"committed FILE_COMMITTED count is {len(committed_events)}, expected {expected_count}")

pdf_events = [ev for ev in receipt_events if ev.get("event_type") == "RECEIPT_PDF_WRITTEN"]
if not pdf_events:
    fail("receipt missing RECEIPT_PDF_WRITTEN event")
pdf_path = Path(pdf_events[-1].get("data", {}).get("path", "")).resolve()
try:
    pdf_path.relative_to(dest_root)
except ValueError:
    fail(f"PDF receipt is outside destination: {pdf_path}")
if not pdf_path.is_file() or pdf_path.stat().st_size <= 0:
    fail(f"PDF receipt missing or empty: {pdf_path}")

# 4. Verify library files match source hashes and staging is empty (I-4, I-5, I-9).
source_by_abs = {str((source_root / rel).resolve()): meta["sha256"] for rel, meta in source_files.items()}
for ev in committed_events:
    data = ev.get("data", {})
    rel_final = data.get("final_path", "")
    if rel_final.startswith("/"):
        fail(f"FILE_COMMITTED final_path must be relative: {rel_final}")
    final_path = (dest_root / rel_final).resolve()
    try:
        final_path.relative_to(dest_root)
    except ValueError:
        fail(f"committed file is outside destination: {final_path}")
    for forbidden in (staging_root, receipts_root):
        try:
            final_path.relative_to(forbidden)
            fail(f"committed file is inside {forbidden.name}: {final_path}")
        except ValueError:
            pass
    if not final_path.is_file():
        fail(f"committed file missing on disk: {final_path}")
    actual_hash = sha256_file(final_path)
    recorded_hash = data.get("hash_sha256")
    if actual_hash != recorded_hash:
        fail(f"library file hash mismatch for {final_path}: actual={actual_hash}, recorded={recorded_hash}")
    rel_src = data.get("path", "")
    if rel_src.startswith("/"):
        fail(f"FILE_COMMITTED path must be relative: {rel_src}")
    src_abs = str((source_root / rel_src).resolve())
    expected_src_hash = source_by_abs.get(src_abs)
    if expected_src_hash is None:
        fail(f"committed source path not in pre-launch snapshot: {src_abs}")
    if actual_hash != expected_src_hash:
        fail(f"library file does not match source snapshot for {final_path}")

if staging_root.exists():
    leftover_files = [
        p for p in staging_root.rglob("*")
        if p.is_file()
    ]
    if leftover_files:
        fail(f"leftover files remain in _ingest_staging: {[str(p) for p in leftover_files]}")

print(f"UI walk verification passed: {expected_count} files verified and committed, source untouched, receipt and PDF present.")
PY
)"
print -r -- "$verify_output" >> "$walk_log"

typeset -F 2 elapsed
elapsed=$(( EPOCHREALTIME - walk_start ))
if (( quiet )); then
    print -r -- "PASS [ui-walk:$card] ${verify_output#UI walk verification passed: } (${elapsed}s, log: .tmp/ui-walk.log)"
else
    print -r -- "$verify_output"
    release_note "PASS: scripts/ui-walk.sh completed successfully (${elapsed}s)."
fi
