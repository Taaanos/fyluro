# Stories and Future Work

This file is the single place for planned features and future work in Fyluro.
The product source of truth is [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md).
Small features stay directly in this file.
Large stories link to a dedicated file in `docs/work/stories/` or `docs/ui-overhaul/`.

Status values: `open`, `in-progress`, `blocked`, `deferred`, `parked`, `done`.

## Summary

| ID | Story | Status | Needs decision | Where |
| --- | --- | --- | --- | --- |
| UI-S6 | UI Overhaul: Accessibility and finish | `in-progress` | No | [story-6-accessibility-finish.md](../ui-overhaul/story-6-accessibility-finish.md) |
| UI-S3 | UI Overhaul: 2 deferred visual checks | `deferred` | No | [story-3-import-states.md](../ui-overhaul/story-3-import-states.md#result-and-open-checks-2026-10-05) |
| ST-1 | Film Mode metadata strategy (RAW and XMP/EXIF options) | `blocked` | Yes (Q1 to Q8 in file) | [film-mode-metadata-strategy.md](stories/film-mode-metadata-strategy.md) |
| ST-8 | Hardware-verified storage writes (fsync and cache bypass) | `done` | No | [hardware-verification-cache-bypass.md](stories/hardware-verification-cache-bypass.md) |
| ST-18 | User-facing UI toggle for hardware verification depth | `parked` | Yes (UX and Settings placement) | [Below](#st-18-user-facing-ui-toggle-for-hardware-verification-depth) |
| ST-19 | Incremental speed and integrity options (preliminary research) | `parked` | Yes (Q1 to Q3 in file) | [incremental-speed-and-integrity-options.md](stories/incremental-speed-and-integrity-options.md) |
| ST-20 | Custom path engine and preset templates | `done` | No | [custom-path-engine.md](stories/custom-path-engine.md) |
| ST-21 | Local Mac folder to library organization on the same volume | `parked` | Yes (Q1 to Q7 in file) | [same-volume-local-folder-organization.md](stories/same-volume-local-folder-organization.md) |
| ST-22 | Preserve and handle Finder tags, labels, and extended attributes | `parked` | Yes (allowlist, exFAT, and duplicate rules) | [Below](#st-22-preserve-and-handle-finder-tags-labels-and-extended-attributes) |
| ST-13 | Single copy stream for rotational HDD destinations | `done` | No | [Below](#completed-stories) |
| ST-14 | Receipt write batching for post-phase bursts | `open` | Yes (benchmark after `ADR-003`) | [Below](#st-14-receipt-write-batching-for-post-phase-bursts) |
| ST-23 | Interactive app UI automation and gated dev hooks | `done` | No | [Below](#completed-stories) |
| ST-24 | Path-scheme mismatch preflight guard and local per-folder cache | `done` | No | [path-scheme-mismatch-guard.md](stories/path-scheme-mismatch-guard.md) |
| ST-25 | Live-hash pre-copy duplicate skip (incremental ingest) | `done` | No | [live-hash-pre-copy-duplicate-skip.md](stories/live-hash-pre-copy-duplicate-skip.md) |
| ST-26 | Standalone read-only archive verification (scrub from receipts) | `parked` | Yes (CLI vs app surface) | [Below](#st-26-standalone-read-only-archive-verification-scrub-from-receipts) |
| ST-27 | Capability B: Same-volume organization by atomic move (Organize) | `parked` | Yes (approve `ADR-013` and Q1 to Q6) | [capability-b-same-volume-organize.md](stories/capability-b-same-volume-organize.md) |
| ST-28 | Duplicate logic audit follow-ups (bug fixes and consolidation) | `open` | Yes (1 API decision) | [Below](#st-28-duplicate-logic-audit-follow-ups) |
| ST-15 | GitHub Actions public release pipeline | `done` | No | [Below](#completed-stories) |
| ST-17 | GitHub Actions CI and E2E test pipeline | `parked` | No (solo dev; revisit for PRs) | [Below](#st-17-github-actions-ci-and-e2e-test-pipeline) |
| ST-16 | Clean-clone synthetic E2E fixtures for public contributors and CI | `done` | No | [Below](#completed-stories) |
| ST-9 | Prevent idle sleep during ingest | `done` | No | [Below](#completed-stories) |
| ST-10 | Live mount detection and Disk Image (.dmg) filtering | `done` | No | [Below](#completed-stories) |
| ST-11 | Graceful CLI signal handling (SIGINT, SIGTERM, SIGHUP) | `done` | No | [Below](#completed-stories) |
| ST-12 | Sanitize control and bidi characters in human CLI output (RT-P2-04) | `done` | No | [Below](#completed-stories) |
| ST-2 | Eject card after a verified import | `open` | Yes (approve ROL-6 note) | [Below](#st-2-eject-card-after-a-verified-import) |
| ST-3 | Setup-mistake prevention (preflight, checklist, layout summary) | `parked` | Yes (scope and layout) | [Below](#st-3-setup-mistake-prevention) |
| ST-4 | Rebrand, app icon, and visual identity | `done` | No | [Below](#completed-stories) |
| ST-5 | Performance audit follow-ups (scan, commit, UI, PDF) | `parked` | No | [Below](#st-5-performance-audit-follow-ups) |
| ST-6 | Red-team and E2E test coverage gaps | `parked` | No | [Below](#st-6-red-team-and-e2e-test-coverage-gaps) |
| ST-7 | Check why `.xmp` sidecars import as `-1.xmp` on a second run | `parked` | No | [Below](#st-7-check-why-xmp-sidecars-import-as--1xmp-on-a-second-run) |
| UI-S0..S5 | UI Overhaul: Foundations, main window, Film Mode, states, PDF, Settings | `done` | No | [ui-overhaul/README.md](../ui-overhaul/README.md) |

---

## Active and blocked stories

### UI-S6. UI Overhaul: Accessibility and finish

- **Status:** `in-progress` (Finding 4 complete; remaining visual, keyboard, and VoiceOver checks open)
- **Depends on:** S0–S5 merged
- **Spec / Invariants:** ROL-6 Sections 2 and 10 (presentation only)
- **Detail file:** [story-6-accessibility-finish.md](../ui-overhaul/story-6-accessibility-finish.md)

**Goal:**
Add VoiceOver labels, Full Keyboard Access checks, contrast checks, and Reduce Motion / Increase Contrast verification across the app.

**Next step:**
Run the live System Events check from a permitted terminal and finish the remaining `UI-S6` checks when scheduled.

---

### UI-S3. UI Overhaul: 2 deferred visual checks

- **Status:** `deferred` (code is done and committed)
- **Detail file:** [story-3-import-states.md](../ui-overhaul/story-3-import-states.md#result-and-open-checks-2026-10-05)

**Goal:**
Capture and review two missing screenshots in the dev app:
1. Reduce Motion turned on (static route arrow while importing).
2. Light appearance on the importing screen.

**Next step:**
Run `scripts/run-dev-app.sh`, capture the two states, and save them in `docs/ui-overhaul/after/`.

---

### ST-1. Film Mode metadata strategy

- **Status:** `blocked` (needs owner answers Q1 to Q8)
- **Type:** Behavior change (needs an ADR and a spec change before code)
- **Spec / Invariants:** I-1, I-4, I-5, I-8, I-9, ROL-6 Sections 3 and 5
- **Detail file:** [film-mode-metadata-strategy.md](stories/film-mode-metadata-strategy.md)

**Goal:**
Decide how Film Mode records shot camera and film data without breaking verification guarantees or leaving RAW files out.

**Next step:**
Answer questions Q1 to Q8 in [film-mode-metadata-strategy.md](stories/film-mode-metadata-strategy.md).

---

### ST-14. Receipt write batching for post-phase bursts

- **Status:** `open` (not started)
- **Type:** Performance evaluation (check `I-6` and Section 10)
- **Spec / Invariants:** I-6, ROL-6 Section 10, `ADR-003`
- **Code:** `Sources/FyluroEngine/ReceiptWriter.swift`, `Sources/FyluroEngine/IngestReceiptEvents.swift`, `Sources/FyluroEngine/IngestPipelinePhases.swift`

**Goal:**
Evaluate the remaining cost of the post-phase loops (`FILE_COPIED`, `FILE_VERIFY_STARTED`, `FILE_VERIFIED`, `FILE_COMMIT_STARTED`, `FILE_COMMITTED`) now that `ADR-003` removed per-line `fsync` calls. On 5,000 files, those loops still run roughly 25,000 `write()` calls, JSON encodes, and `onLineAppended` callbacks.

**Questions to evaluate:**
1. Measure CPU and wall time of the 5,000-file loops with `ADR-003` active.
2. Decide if buffering burst `write()` calls into one buffer improves speed enough to justify the complexity.
3. Define how `injectedDestinationAppendFailureAtEventIndex` and `onLineAppended` behave across a multi-event write buffer (and check overlap with `ST-5` Finding G).
4. Check if `FILE_VERIFY_STARTED` and `FILE_VERIFIED` still add value when written back-to-back after verification ends.

**Next step:**
Benchmark a 5,000-file ingest after `ADR-003` and decide whether burst `write()` batching is needed.

---

### ST-25. Live-hash pre-copy duplicate skip (incremental ingest)

- **Status:** `done` (2026-12-27; Slices 1, 1.5, 2, 3, and 4 complete)
- **Type:** Behavior and performance change (`ADR-012` and `ROL-6` updated in Slices 1 and 4)
- **Spec / Invariants:** I-1 to I-10, ROL-6 Sections 1, 3, 5, 7, 8, 9, 10, 11, and 12, `ADR-001`, `ADR-005`, `ADR-008`, `ADR-009`, `ADR-010`, `ADR-012`
- **Detail file:** [live-hash-pre-copy-duplicate-skip.md](stories/live-hash-pre-copy-duplicate-skip.md)

**Goal:**
Skip staging and verifying files that already exist in the destination library with matching live SHA-256 hashes.
This removes wasted staging writes and lowers required free space on incremental card offloads without weakening `I-1` to `I-10`.

**Next step:**
Align sibling `fyluro-site` (`content/docs/`) docs when ready. Standalone archive scrubbing remains tracked in `ST-26`.

---

### ST-24. Path-scheme mismatch preflight guard and local per-folder cache

- **Status:** `done` (2026-12-26)
- **Type:** Behavior change (`ADR-010` and spec update before code)
- **Spec / Invariants:** I-1, I-2, I-6, I-7, I-9, I-10, ROL-6 Sections 1, 3, 4, 7, 9, 10, 11, 12
- **Detail file:** [path-scheme-mismatch-guard.md](stories/path-scheme-mismatch-guard.md)

**Goal:**
Stop accidental split archives when a run uses a different path scheme than the latest qualifying receipt in `<DEST>/_ingest_receipts/`.
Use a local plist cache in Application Support validated against `_ingest_receipts/` metadata to keep `I-9` unchanged and reduce HDD seeks.

**Next step:**
Align sibling `fyluro-site` (`content/docs/`) docs when ready.

---

### ST-28. Duplicate logic audit follow-ups

- **Status:** `open` (added 2026-12-29; Slices 1–7 and `ImportPathScheme` cleanup done)
- **Type:** Bug fixes and refactoring (`ADR-009` compliant)
- **Spec / Invariants:** I-1, I-2, I-5, I-6, I-9, `ADR-005`, `ADR-009`, `ADR-012`
- **Detail file:** [duplicate-logic-audit-2026-12-29.md](../audits/duplicate-logic-audit-2026-12-29.md)

**Goal:**
Fix the 10 active bugs and divergences found in the 2026-12-29 duplicate logic review.
Consolidate repeated logic across `FyluroCore`, `FyluroEngine`, `fyluro`, `fyluroLauncher`, `scripts/`, and `Tests/` in 7 vertical slices.

**Completed:**
- Slices 1–7 are complete (`080052b`, `aeccea0`, `08a1dc3`, `a1149c4`, `5519a95`, `eeefeba`, `2aa655d`, `7a3f446`, `466f1a9`, `b745451`).
- Commit `5519a95` removed the unused `ImportPathScheme` methods (`pathPrefixComponents`, `chronologicalComponents`, `compressionDirectoryName`).
- **Date range rule resolved:** Setup preview and receipt summaries both fall back to `mtime` for undated files via `MediaCandidate.summaryDateRange(for:)`.

**Open decisions:**
1. **Built-in presets:** Should `"Camera First (Day)"` move into `FolderTemplate.builtInPresets`, or stay app-only?

**Next step:**
Confirm the remaining built-in preset decision above. Then align the behavior and close ST-28.

---

## Parked future work

### ST-2. Eject card after a verified import

- **Status:** `open` (design settled 2026-12-08; not started)
- **Source:** Moved from `docs/ui-overhaul/README.md` (2026-10-03 plan)
- **Spec / Invariants:** I-1, ROL-6 Section 2

**Goal:**
Let the user eject the source card after a verified import from the Complete screen.
This fits `I-1` because ejecting unmounts the card only after ingest ends.

**Decisions (owner, 2026-12-08):**
- **Trigger:** An Eject button on the Complete screen. Auto-eject is optional.
- **Auto-eject:** Off by default. A Preferences setting turns it on.
- **Enable rule:** Eject only after a fully verified import with no failures.
- **Scope:** Show eject only for ejectable external volumes. Do not show it for internal folders.
- **Failure:** Show the error and the blocking reason, if known. Let the user retry. Never force the unmount.
- **Feedback:** Show "Card ejected. Safe to remove."
- **CLI:** Add an `--eject` flag with the same rules.
- **Writes:** Eject only unmounts. It never writes to the source (I-1).

**Draft ROL-6 note (needs owner approval):**
Add to Section 2: "After a run ends as `VERIFIED` with no failed files, the user or an opt-in setting can eject the source volume. Eject only unmounts the volume. It runs after ingest ends and never writes to the source. If unmount fails, the app reports the error and leaves the volume mounted."

**Next step:**
Approve the ROL-6 note. Then build the smallest change. Add tests for the enable rule and the failure path. Update the user docs in `fyluro-site`.

---

### ST-3. Setup-mistake prevention

- **Status:** `parked`
- **Source:** Moved from `docs/ui-overhaul/README.md` (2026-10-03 plan)
- **Spec / Invariants:** ROL-6 Sections 2, 4, and 10

**Goal:**
Prevent setup mistakes with a preflight confirmation sheet, a readiness checklist, or a clear layout summary on the main screen.

**Next step:**
Decide whether this is still needed after the UI overhaul, then scope a small story.

---

### ST-5. Performance audit follow-ups

- **Status:** `parked`
- **Detail files:**
  - [performance-audit-2026-07-16.md](../audits/performance-audit-2026-07-16.md)
  - [performance-audit-2026-07-16-part2.md](../audits/performance-audit-2026-07-16-part2.md)

**Goal:**
Implement the remaining performance improvements that do not weaken verification or durability (`I-5`, `I-6`, `ADR-001`):
- Round 1 remaining: Finding 3 (sidecar sibling cache threading), Finding 4 (regex re-scan in `EmbeddedVideoMetadataTextParser`).
- Round 2 remaining: Findings B to H (hoist normalizer regexes, CLI logger formatter, `isOpaqueModelCode` strip, `createDirectory` dedup, triple `CameraLabeler.infer`, Launcher receipt-preview coalescing, PDF font memoization).

**Next step:**
Pick the next item from "Suggested action sequence" in [performance-audit-2026-07-16-part2.md](../audits/performance-audit-2026-07-16-part2.md#L369-L382) when speed work is needed.

---

### ST-6. Red-team and E2E test coverage gaps

- **Status:** `parked`
- **Detail files:**
  - [Tests/e2e-ingest-matrix.md](../../Tests/e2e-ingest-matrix.md#known-coverage-gaps-spec-requirements-with-no-matrix-row)
  - [red-team-ingest-test-matrix.md](../testing/red-team-ingest-test-matrix.md)

**Goal:**
Close the remaining test gaps listed in the test matrices:
- Automate `E2E-037` (duplicate detection scope across the library) and `E2E-038` (concurrent runs against one destination).
- Cover the 10 unmapped spec requirements listed under "Known Coverage Gaps" in `Tests/e2e-ingest-matrix.md`.

**Next step:**
Pick one high-impact scenario from "Known Coverage Gaps" and add a unit or E2E test.

---

### ST-7. Check why `.xmp` sidecars import as `-1.xmp` on a second run

- **Status:** `parked`
- **Source:** Moved from `docs/ui-overhaul/README.md`

**Goal:**
Confirm why `.xmp` sidecars received a `-1.xmp` conflict rename on a second import of the test card.
Inspect the S4 PDF receipt or `.ndjson` receipt for a two-run test to confirm whether the source `.xmp` bytes changed or another cause triggered the conflict.

**Next step:**
Run two imports of a card with `.xmp` sidecars, inspect the S4 PDF receipt, and either close this item or open a `KI-N` bug in [bugs.md](bugs.md).

---

### ST-17. GitHub Actions CI and E2E test pipeline

- **Status:** `parked` (split from `ST-15` on 2026-11-20)
- **Type:** Tooling and CI workflow
- **Related:** [github-actions-ci.md](stories/github-actions-ci.md), [run-e2e-tests.sh](../../scripts/run-e2e-tests.sh)

**Goal:**
Run `swift test`, `build-e2e-fixtures.py --check`, and a quota-safe [run-e2e-tests.sh](../../scripts/run-e2e-tests.sh) workflow on pull requests and pushes to `main`.

**Why parked:**
The owner currently works solo without pull requests and runs tests locally. Revisit this story when contributors join or pull-request checks are needed.

**Next step:**
Measure `swift test` and `*e2e*-test.sh` runtimes on a GitHub `macos-15` runner, confirm headless compatibility, and add `.github/workflows/ci.yml`.

---

### ST-18. User-facing UI toggle for hardware verification depth

- **Status:** `parked` (split from `ST-8` on 2026-11-20)
- **Type:** Behavior and UI setting (needs spec and ADR review before code)
- **Spec / Invariants:** I-5, I-10, ROL-6 Sections 3 and 8, `ADR-001`, `ADR-005`
- **Related:** [hardware-verification-cache-bypass.md](stories/hardware-verification-cache-bypass.md), [005-hardware-verification-cache-bypass.md](../decisions/005-hardware-verification-cache-bypass.md)

**Goal:**
Expose the engine's `hardwareVerification` flag (`F_FULLFSYNC` and `F_NOCACHE`, currently on by default) as a user-facing toggle in Settings (for example in the `Transfers` tab) with clear speed and durability trade-off notices for slow external mechanical hard drives.

**Why parked:**
`ST-8` enabled direct hardware verification by default and gated it behind `IngestRequest.hardwareVerification` and `StagingCopyEngine.Configuration.hardwareVerification`. We will add the UI setting later if users with slow external drives need it.

**Next step:**
Decide the Settings tab placement, warning copy, and whether the setting is app-only or also exposed on the CLI, then update `ROL-6` and `ADR-005`.

---

### ST-19. Incremental speed and integrity options (preliminary research)

- **Status:** `parked` (preliminary research added 2026-11-20)
- **Type:** Preliminary research and design evaluation (needs owner answers Q1 to Q3, an ADR, and spec review)
- **Spec / Invariants:** I-2, I-3, I-5, I-7, ROL-6 Sections 1, 3, 7, 8, and 11, `ADR-001`, `ADR-005`
- **Detail file:** [incremental-speed-and-integrity-options.md](stories/incremental-speed-and-integrity-options.md)

**Goal:**
Evaluate incremental speed options that keep HDD and SSD wear equal or lower: live-hash pre-copy duplicate checks against the final library (Option 0, zero integrity loss), OS-cached verification (Option 1, `ST-18`), sampled physical read-back on large files (Option 2), metadata duplicate skips (Option 3), and size-only verification (Option 4).

**Next step:**
Option 0 is now tracked in [ST-25](stories/live-hash-pre-copy-duplicate-skip.md).
Keep the remaining options in [incremental-speed-and-integrity-options.md](stories/incremental-speed-and-integrity-options.md) parked until speed-vs-integrity trade-offs are revisited.

---

### ST-20. Custom path engine and preset templates

- **Status:** `done` (2026-12-26)
- **Type:** Behavior and UI feature (`ADR-011` and `ROL-6` amendments in Slice 1)
- **Spec / Invariants:** I-1 to I-10, ROL-6 Sections 1–7 and 9–12, [custom-folder-schemes.md](../specs/custom-folder-schemes.md), [ADR-011](../decisions/011-tokenized-custom-folder-schemes.md)
- **Detail file:** [custom-path-engine.md](stories/custom-path-engine.md)

**Goal:**
Let users assemble destination folder schemas in `Fyluro.app` from 8 allowlisted tokens (`YYYY`, `MM`, `DD`, `YYYYMM`, `YYYYMMDD`, `camera_model`, `media_type`, `raw_split`) and `-`/`_` separators.
Include built-in v1 presets, `PathTemplates.json` persistence, Film Mode `{DD}` notice, folder-tree previews, and `ADR-010` compatibility.

**Next step:**
Align sibling `fyluro-site` (`content/docs/`) docs when ready.

---

### ST-21. Local Mac folder to library organization on the same volume

- **Status:** `parked` (added 2026-12-02; needs refinement and ADR)
- **Type:** Behavior and storage feature (needs an ADR and spec updates before code)
- **Spec / Invariants:** I-1, I-2, I-3, I-4, I-5, I-7, I-8, I-9, I-10, ROL-6 Sections 1, 3, 7, 8, and 11, `ADR-001`, `ADR-004`, `ADR-005`
- **Detail file:** [same-volume-local-folder-organization.md](stories/same-volume-local-folder-organization.md)

**Goal:**
Support organizing a local Mac folder into a Fyluro library on the same volume.
Document APFS `clonefile(2)` benefits, quirks, and invariant trade-offs so we can pick up this design cleanly later.

**Next step:**
Decide open questions 1 to 7 in [same-volume-local-folder-organization.md](stories/same-volume-local-folder-organization.md), then write an ADR before changing the spec or engine.

---

### ST-22. Preserve and handle Finder tags, labels, and extended attributes

- **Status:** `parked` (tentative; added 2026-12-02)
- **Type:** Behavior feature (needs spec review before code)
- **Spec / Invariants:** I-2, I-4, I-5, I-8, I-9, ROL-6 Sections 3 and 7
- **Related:** `ST-21`

**Goal:**
Preserve useful macOS Finder metadata when organizing local Mac folders into a library, without copying unsafe system attributes.

**Scope and risks to evaluate:**
- **Allowlist instead of copy-all:** Copy only user Finder metadata (such as `com.apple.metadata:_kMDItemUserTags`, `com.apple.FinderInfo` label bits, and `com.apple.metadata:kMDItemFinderComment`). Skip system attributes such as `com.apple.quarantine`, `com.apple.provenance`, and `com.apple.macl`.
- **exFAT and AppleDouble (`._*`) files:** On exFAT destinations, writing extended attributes creates hidden `._*` sidecar files. Check how this interacts with `I-9` and duplicate scanning.
- **Duplicate handling (`I-2`):** Decide what happens when a source file matches an existing library file by hash, but carries different Finder tags. Updating the existing library file would conflict with `I-2`.
- **Verification scope (`I-5`):** Data-fork SHA-256 verification does not cover extended attributes. Define whether Fyluro verifies copied attributes separately or records warnings when the destination filesystem drops them.
- **Interaction with `ST-21` (`clonefile`):** APFS `clonefile(2)` copies all extended attributes automatically. If `ST-21` uses cloning, Fyluro still needs the same attribute strip/allowlist policy.

**Next step:**
Confirm the attribute allowlist, exFAT behavior, and duplicate-tag rule when local Mac folder organization (`ST-21`) starts.

---

### ST-26. Standalone read-only archive verification (scrub from receipts)

- **Status:** `parked` (added 2026-12-27)
- **Type:** New read-only workflow (CLI and/or app)
- **Spec / Invariants:** I-2, I-5, I-9, ROL-6 Sections 3 and 10, `ADR-001`, `ADR-005`
- **Related:** [live-hash-pre-copy-duplicate-skip.md](stories/live-hash-pre-copy-duplicate-skip.md) (`ST-25`)

**Goal:**
Let users verify an existing destination archive months after formatting the source card.
Re-read committed library files and compare their live SHA-256 hashes against `final_path`, `bytes`, and `hash_sha256_source` in `_ingest_receipts/*.ndjson`.

**Design notes:**
- Acts like an ASC MHL verify pass or a user-space ZFS scrub.
- Never modifies library files (`I-2`, `I-9`).
- Uses `F_NOCACHE` so reads test physical storage instead of OS RAM cache (`ADR-005`).
- Reports missing files, size changes, and hash mismatches clearly.
- Receipts remain forensic records and never let a future ingest skip verification (`I-5`).

**Next step:**
Decide whether this workflow ships in the CLI first, the app first, or both.

---

### ST-27. Capability B: Same-volume organization by atomic move (Organize)

- **Status:** `parked` (tentative; added 2026-12-27; owner may or may not revisit)
- **Type:** New workflow / architecture (needs owner approval of `ADR-013` and `ROL-6` updates before code)
- **Spec / Invariants:** I-1 to I-10 (Ingest unchanged), proposed O-1 to O-8, ROL-6 Sections 1, 3, 4, 7, 8, 10, and 11, `ADR-013`
- **Detail file:** [capability-b-same-volume-organize.md](stories/capability-b-same-volume-organize.md)
- **Related:** `ST-21`, `ST-22`, `ST-25`, `ST-26`, `ADR-010`, `ADR-012`

**Goal:**
Provide a separate **Organize** workflow that moves media between two non-overlapping folders on the same fixed volume without copying bytes.
Use atomic `RENAME_EXCL` moves, zero file deletions, `ORGANIZED` receipts, and receipt-backed Undo while keeping Ingest pure.

**Next step:**
Revisit only if needed; then approve `ADR-013` and answer Q1 to Q6 in [013-capability-b-same-volume-organize.md](../decisions/013-capability-b-same-volume-organize.md#open-questions) before updating `ROL-6`.

---

## Completed stories

- **ST-4 (2026-11-25):** Brand, app icon, and visual identity finalized (`Fyluro`, Icon Composer `.icon` bundle, and `fyluro.thanosam.com`).
- **UI-S0 to UI-S5:** Foundations, main window, Film Mode sheet, import states, PDF receipt, and Settings. See [ui-overhaul/README.md](../ui-overhaul/README.md).
- **ST-9 (2026-11-15):** Prevent idle sleep during ingest. `IngestSession.run()` now acquires `kIOPMAssertionTypePreventUserIdleSystemSleep` via `IdleSleepAssertion.swift` and releases it in a `defer` block. Fixes [KI-9](bugs.md#ki-9-the-engine-does-not-prevent-idle-sleep-during-an-import).
- **ST-10 (2026-11-15):** Live mount detection and Disk Image (`.dmg`) filtering. `LauncherViewModel` now watches `NSWorkspace` mount and unmount notifications while idle on setup, and `LauncherVolumeInspector` excludes disk images via Disk Arbitration. Fixes [KI-7](bugs.md#ki-7-the-app-does-not-detect-a-card-that-the-user-inserts-after-it-opens).
- **ST-11 (2026-11-15):** Graceful CLI signal handling (`SIGINT`, `SIGTERM`, `SIGHUP`). `CLISignalMonitor` and `CLISignalCoordinator` capture termination signals during CLI ingest, cancel `IngestSession` on the first signal so evidence and aborted receipts are kept (`I-6`, `I-7`), and exit immediately on a second signal. Covered by `CLISignalHandlerTests` and `scripts/e2e-cli-signal-cancellation-test.sh`.
- **ST-12 (2026-11-15):** Sanitize control and bidi characters in terminal CLI output (`RT-P2-04`). `TerminalTextSanitizer` escapes C0, DEL, C1, line-separator, and bidi control characters as `\u{XXXX}` in `StructuredLogger`, human `FinalSummaryRenderer` output, `VolumeResolver`, and camera catalog warnings. Exact filenames stay unchanged on disk, in NDJSON receipts (`I-6`), and in `--json` summaries. Covered by `TerminalTextSanitizerTests`, `FinalSummaryRendererTests`, and `scripts/e2e-hostile-filenames-test.sh`.
- **ST-13 (2026-11-16):** Safe single copy stream default and IOKit destination medium detection. `IOKitDestinationMediumDetector` detects `rotational_hdd`, `solid_state`, or `unknown` at session start and logs `destination_medium_type` in `SESSION_STARTED` and `command_started`. App, CLI, and engine default `max_parallel_copies` to `1`; explicit CLI `--max-parallel-copies` flags remain honored. Settings adds a `Transfers` tab showing the detected medium, locking HDDs to `1`, and allowing `1` or `2` on non-HDD destinations. Covered by `DestinationMediumDetectorTests`, `LauncherTransferSettingsTests`, and `FyluroCLIParallelCopiesTests`.
- **ST-16 (2026-11-16):** Clean-clone synthetic E2E fixtures. Added deterministic pure-Python builders in `scripts/build-e2e-fixtures.py` (`--synthetic`, default) for `SD_CARD1` and `SD_CARD2` (43 files, ~14 KB), updated `Tests/TestingDirs/fixture-manifest.json`, and updated E2E and smoke test scripts to generate synthetic fixtures automatically when absent. See [synthetic-e2e-fixtures.md](stories/synthetic-e2e-fixtures.md).
- **ST-15 (2026-11-20):** GitHub Actions public release pipeline. Added `.github/workflows/release.yml` on `macos-26` (Xcode 26) to run `swift test`, `scripts/run-e2e-tests.sh`, `scripts/package-macos-app.sh`, `scripts/release-app-smoke-test.sh`, `actions/attest-build-provenance`, and GitHub Release creation on `v*.*.*` tags or `workflow_dispatch`. Updated `README.md` with `.sha256`, `gh attestation verify`, and Gatekeeper instructions. Verified on `macos-26` via `workflow_dispatch` (run `44694313657`). See [github-actions-ci.md](stories/github-actions-ci.md).
- **ST-8 (2026-11-20):** Hardware-verified storage writes (Option C: two-pass batch copy and unbuffered verify). `StagingCopyEngine` now runs Pass 1 (copy all files to staging via POSIX file descriptors with `F_NOCACHE` on staging writes, storing `sourceHash` in memory), issues one `fcntl(fd, F_FULLFSYNC)` barrier on the destination volume (with `fsync` fallback) after Pass 1 finishes, and runs Pass 2 (verify all staged files with `F_NOCACHE`, per-chunk cancellation checks, and live `.phaseChanged(.verify)` / `.fileVerifyProgress` / `.fileVerified` events). Launcher UI now splits Copy (`18% -> 52%`) and Verify (`52% -> 86%`) progress bands with live verified-item text. Gated behind `hardwareVerification: Bool = true` on `IngestRequest` and `StagingCopyEngine.Configuration`, and recorded as `hardware_verification` in `SESSION_STARTED` and `command_started`. Future UI toggle parked as `ST-18`. See [hardware-verification-cache-bypass.md](stories/hardware-verification-cache-bypass.md) and [005-hardware-verification-cache-bypass.md](../decisions/005-hardware-verification-cache-bypass.md).
- **ST-23 (2026-12-20):** Interactive app UI automation and gated dev hooks. Added `#if FYLURO_DEV_HOOKS` `LauncherDevHooks` with isolated `UserDefaults` and `--dev-hooks` / `--build-only` flags on `scripts/run-dev-app.sh` (Slice 1), stable `LauncherAccessibilityID` identifiers with headless AX tests (Slice 2), and `scripts/ui-walk.sh` driving setup, Film Mode sheet, Import, Complete, and Settings with on-disk `I-1`/`I-4`/`I-5`/`I-6`/`I-9` checks (Slice 3). Verified on macOS 27.3 from Terminal. See [app-ui-automation-and-dev-hooks.md](stories/app-ui-automation-and-dev-hooks.md).
