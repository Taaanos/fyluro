# INV-2: Live UI flow checks and `/private/var` commit path mismatch

**Status:** Closed (2026-12-29) — all 4 findings fixed in code (`KI-16`, `LauncherViewModelReceiptPipeline`, `scripts/ui-walk.sh --quiet`/`-25211`, and `UI-S6`).
**Opened:** 2026-12-20
**Kind:** Live UI flow check and bug investigation enabled by ST-23.
**Related:** [ST-23](../work/stories/app-ui-automation-and-dev-hooks.md), [KI-16](../work/bugs.md#ki-16-commit-aborts-when-destination-path-uses-privatevar-or-privatetmp), [KI-2](../work/bugs.md#ki-2-verified-does-not-show-files-that-were-skipped), [KI-5](../work/bugs.md#ki-5-stop-import-is-slow-during-the-scan), [KI-6](../work/bugs.md#ki-6-one-inventory-row-can-cover-files-with-different-camera-model-codes), [UI-S6](../ui-overhaul/story-6-accessibility-finish.md).

## Scope

This report records live System Events UI checks against `dist/Fyluro-dev.app` (`com.thanosam.fyluro.dev`).
Each scenario used isolated `FYLURO_DEV_*` paths, an isolated `UserDefaults` suite, and an isolated `FYLURO_CAMERA_CATALOG_PATH`.
No invariant was broken (`I-1`, `I-6`, and `I-7` passed where checked).

## Scenario summary

| Scenario | Card / Setup | Status | Key evidence | Invariants |
| --- | --- | --- | --- | --- |
| Baseline walk (`scripts/ui-walk.sh`) | `SD_CARD2` (19 photos, 10 videos) | `FAIL` | Setup and Film Mode sheet passed. Commit aborted with `KI-16` on `IMG_1765.CR2`. | `I-1` not reached; `I-6` receipt written |
| A — Re-import + Import Another Card | `SD_CARD1` | `BLOCKED` | Run 1 and Run 2 both aborted with `KI-16` on `A001_06041206_C097.mov`. | `I-1` PASS |
| B — Film Mode end-to-end | `SD_CARD1` + Film Mode enabled | `BLOCKED` | Sheet applied (`film_mode=enabled`). Import aborted with `KI-16`. | `I-1` PASS |
| C1 — Empty source folder | Empty directory | `PASS` | `Import` stayed disabled. Screen showed `No Supported Media Found`. | — |
| C2 — Overlapping source and destination | `dest = source/subdest` | `PASS` | Launched `idle`. `Import` stayed disabled. | — |
| C3 — Unreadable file (`KI-2` check) | `SD_CARD1` + `chmod 000` JPEG | `PARTIAL` | Setup showed `1 file could not be read and will be skipped.` Commit aborted with `KI-16`. | `I-1` PASS |
| D — Mid-import Stop Import | 120 × ~4 MB JPEGs (~480 MB) | `PASS` | Reached `stopped_by_user` in `0.002s`. All 5 failure buttons appeared. | `I-1` PASS, `I-6` (1 receipt), `I-7` (102 staging files kept) |
| E — Settings (Library + Camera Labels) | `SD_CARD2` + isolated catalog | `PARTIAL` | Scratch script did not find the `Camera Labels` tab. `KI-6` check remains open. | `I-1` PASS |
| F — Window lifecycle + AX quick-audit | `SD_CARD1` | `PASS` | `⌘W` closed main window (`1 -> 0`). `⌘N` reopened it (`0 -> 1`). Found 7 Setup and 13 Film Mode AX gaps. | — |

## Finding 1 — `KI-16`: Commit aborts on `/private/var` vs `/var` destination paths (high priority)

- **Code:** `Sources/FyluroEngine/StagingCommitEngine.swift` (`relativePathComponents(for:)`, lines 598–609).
- **Caller:** `Sources/FyluroEngine/IngestPipelinePhases.swift` (line 822) passes `context.destinationURL` directly to `StagingCommitEngine`.
- **Invariants involved:** `I-9` (guard false positive), `I-1`, `I-7`.

**Observed error:**
```text
Failed to resolve final path: Destination path /private/var/folders/t_/.../destination/2026/202606/canon-eos-5d-mark-ii/Photos/IMG_1765.CR2 is outside library root /var/folders/t_/.../destination
```

**Root cause:**
1. `relativePathComponents(for:)` normalizes both paths with `URL.standardizedFileURL`.
2. On macOS, `standardizedFileURL` strips `/private` when a path exists on disk (`destinationRoot`).
3. It keeps `/private` when a target file path does not yet exist (`targetURL`).
4. Comparing `targetComponents` (`["/", "private", "var", ...]`) with `rootComponents` (`["/", "var", ...]`) fails for every planned file.

**Impact:**
- Every import under `/private/var` or `/private/tmp` (including `pwd -P` temp folders in `scripts/ui-walk.sh`) aborts during commit.
- No source file changes (`I-1`).
- Staging files remain on disk (`I-7`).

**Suggested fix direction:**
- Normalize `destinationRoot` and `targetPath` with the same symlink-resolution rule inside `relativePathComponents(for:)`.
- Keep the `I-9` / `KI-10` symlink containment guard intact.
- Add a regression test in `IngestSimulationTests` or `StagingCommitEngine` tests with a `/private/var` or `/private/tmp` destination root.

## Finding 2 — Extra `source_scan=ready` dev-log events during active import (low priority)

- **Code:** `Sources/fyluroLauncher/LauncherViewModelReceiptPipeline.swift` (line 65) and `Sources/fyluroLauncher/LauncherViewModel.swift` (`sourceScanState` `didSet`, lines 69–95).

**Observed evidence:**
During the `SD_CARD2` import (`run_state=running`), `dev-state.ndjson` logged four `source_scan` events with `state=ready` and rising counts:
- `photo_count=1`, `video_count=0`
- `photo_count=7`, `video_count=3`
- `photo_count=15`, `video_count=5`
- `photo_count=19`, `video_count=10`

**Root cause:**
`LauncherViewModelReceiptPipeline.swift` assigns `sourceScanState = .ready(summary)` on scan progress updates during an active run.
Each assignment triggers the `sourceScanState` `didSet` dev log.

**Suggested fix direction:**
- Use `.scanning(summary)` for in-flight scan progress updates.
- Set `sourceScanState = .ready(summary)` only when the scan completes.

## Finding 3 — `scripts/ui-walk.sh` token economy and preflight gaps (tooling)

- **Code:** `scripts/ui-walk.sh` (lines 97–108 and `osascript` step calls).

**Issues found:**
1. **Misleading preflight:** `ui-walk.sh` only checks `UI elements enabled`. It returned `true` even when assistive access was denied with `-25211`. `findMainWindow` swallowed `-25211` in a `try` block and waited 30 seconds before timing out.
2. **Verbose stdout:** `osascript "$ui_driver" ...` printed large raw AppleScript element lists during `Step 1/5` and `Step 3/5`. The script does not discard AppleScript return values and has no `--quiet` flag.
3. **macOS 27 permission note:** Under **System Settings → Privacy & Security → System & App Protection Override**, `dist/Fyluro-dev.app` (`com.thanosam.fyluro.dev`) is separate from `Fyluro.app`. Add `Fyluro-dev.app` and set it to **Always**.

**Suggested fix direction:**
- Add a window-count probe (or propagate `-25211`) in preflight.
- Redirect unneeded AppleScript return output to `/dev/null`.
- Add a `--quiet` mode to match `scripts/test-quiet.sh` and `scripts/run-e2e-tests.sh --quiet`.

## Finding 4 — `UI-S6` accessibility quick-audit baseline

A quick System Events audit checked interactive controls (`AXButton`, `AXCheckBox`, `AXPopUpButton`, `AXTextField`, `AXRadioButton`) for empty `AXTitle` and `AXDescription`:
- **Setup screen:** `7` controls had empty `AXTitle` and `AXDescription`.
- **Film Mode sheet:** `13` controls had empty `AXTitle` and `AXDescription`.

**Status (2026-12-20, branch `ui/s6-accessibility-finish`):**
- Added `Tests/fyluroLauncherTests/LauncherAccessibilityAuditTests.swift` to audit app-owned interactive controls across all launcher screens.
- Fixed every app-owned gap found in-process: Film Mode sheet `7 -> 0`, Settings Library `3 -> 0`, Settings Camera Labels `1 -> 0`.
- Added explicit labels for Setup source/destination and Film Mode row buttons.
- Live System Events re-check blocked in this terminal by `-25211` (`osascript is not allowed assistive access`).
- See [story-6-accessibility-finish.md](../ui-overhaul/story-6-accessibility-finish.md) for full details.

## Verified healthy flows

- **C1 (Empty source):** `Import` stays disabled. Screen displays `No Supported Media Found`.
- **C2 (Overlapping paths):** App launches `idle`. `Import` stays disabled.
- **C3 (Unreadable file setup warning):** Scan Preview displays `1 file could not be read and will be skipped.`
- **D (Mid-import Stop Import):** Clicking `Stop Import` stopped the run in `0.002s` (`stopped_by_user`). One receipt stayed (`I-6`). 102 staging files stayed (`I-7`). Source stayed untouched (`I-1`). All five failure buttons appeared (`showStaging`, `showReceipt`, `showDestination`, `importAnotherCard`, `backToSetup`).
  - Note: checking `Import` `0.5s` after clicking `Back to Setup` reported `enabled=false` while the large card rescanned.
- **F (Window lifecycle):** `⌘W` closed the main window (`1 -> 0`). `⌘N` reopened it (`0 -> 1`) with `fyluro.setup.import` present.

## Next-chat checklist

1. Fix `KI-16` in `Sources/FyluroEngine/StagingCommitEngine.swift` and add a `/private/var` or `/private/tmp` regression test.
2. Add `--quiet` output and a `-25211` preflight check to `scripts/ui-walk.sh`.
3. Re-run `scripts/ui-walk.sh --skip-build --card SD_CARD2`.
4. Re-run the blocked UI flows:
   - Scenario A (idempotent re-import and `Import Another Card` reset)
   - Scenario B (Film Mode end-to-end import and RAW skip notice)
   - Scenario C3 (completion warning banner vs `VERIFIED` wording for `KI-2`)
   - Scenario E (Settings Library layout apply, Camera Labels save, and `KI-6`)
5. Fix `sourceScanState` progress updates in `Sources/fyluroLauncher/LauncherViewModelReceiptPipeline.swift`.
6. Finding 4 in-process fixes and audit test complete on `ui/s6-accessibility-finish`. Re-run live System Events check from a permitted terminal during [UI-S6](../ui-overhaul/story-6-accessibility-finish.md).
