# ST-24: Path-scheme mismatch preflight guard and local per-folder cache

**Status:** `in-progress` (Slices 1 and 2 complete; Slice 3 next)
**Raised:** 2026-12-26 · **Type:** Behavior change (`ADR-010` and spec update)
**Related:** `I-2`, `I-6`, `I-7`, `I-9`, `I-10`, [ROL-6-spec-and-invariants.md](../../ROL-6-spec-and-invariants.md) (Sections 1, 3, 4, 7, 9, 10, 11, 12), [custom-path-engine.md](custom-path-engine.md) (`ST-20`).

## Why this story exists

Duplicate detection in Fyluro is path-scoped (`I-2`, `ROL-6` Section 7).
If you ingest the same card into an archive under a different path scheme, every file resolves to a new path.
Fyluro does not match existing library files as duplicates.
The archive gets a duplicate set and a split folder structure.

A common trigger is one Mac with global scheme settings shared across multiple archives.
For example, you may use a granular scheme for your own archive and a simplified scheme for a partner's archive.

## Settled owner decisions (2026-12-26)

1. **Source of truth:** Use existing NDJSON receipts in `<DEST>/_ingest_receipts/`.
   - `SESSION_STARTED` and `SUMMARY` already record `path_scheme`.
   - Keep `path_scheme` unchanged to preserve the locked receipt contract.
   - Existing archives get protection with no migration.

2. **Local per-folder cache:** Store a plist cache at `~/Library/Application Support/Fyluro/DestinationPathSchemeCache.plist`.
   - Do not write a scheme marker or plist on the destination drive (`I-9` stays unchanged).
   - Key each cache entry by volume UUID and relative path.
   - Store the `_ingest_receipts/` directory modification time and `.ndjson` file count with each entry.
   - Validate those values before trusting the cache.
   - Re-scan receipts when `_ingest_receipts/` changes (for example, after a CLI run or a run on another Mac).
   - Deleting the plist is safe because receipts rebuild the cache.

3. **Receipt evidence rule:** Count a receipt only when it proves files exist in the library under its `path_scheme`.
   - Ignore `dry_run: true` receipts.
   - Ignore runs with `committed == 0` and `duplicate_not_copied == 0`.
   - Count aborted runs when `committed > 0`, because `I-7` keeps those committed files in the library.
   - Count reruns when `duplicate_not_copied > 0`, because they prove library files exist at those paths.
   - Count crashed non-dry-run receipts (no `SESSION_FINISHED`) only if they contain `FILE_COMMIT_STARTED` or `FILE_COMMITTED`.
   - Compare against the **latest qualifying receipt** only.
   - Never treat unreadable `.ndjson` receipts as empty. Surface an explicit unreadable-receipt block or warning.

4. **Real runs vs. dry runs:**
   - **Real runs:** Block in preflight before creating a receipt or staging folder unless explicitly overridden.
   - **Dry runs:** Proceed on mismatch. Emit a warning naming both schemes. Record mismatch fields in the dry-run receipt. Never update the local plist cache from a dry run.

5. **App UX (Setup view):**
   - Check the destination scheme when the user selects a destination folder.
   - If the archive scheme differs from Settings, show an inline notice naming both schemes.
   - Disable **Import** until the user chooses one action:
     - Primary (safe): **"Use Archive's Scheme for This Import."** Applies the archive scheme to this run only (`I-10`) and leaves Settings unchanged.
     - Secondary (guarded): **"Keep My Scheme for This Import."** Warns that earlier files will not match as duplicates, sets a per-run override, and records it in the receipt.
   - Do not add automatic scheme switching yet. Defer that to a future opt-in story.

6. **Tokenized paths (`ST-20`) compatibility:**
   - Compare schemes by canonical `path_scheme` string.
   - Parse the string to `ImportPathScheme` on a best-effort basis.
   - Future unknown token templates still trigger a safe mismatch guard.

## Plan Handshake

Approval is required before code changes begin.
This change touches a state machine, a locked receipt contract (additive fields), the spec, an ADR, and more than 5 files.

### Affected modules and files

**`FyluroCore` (pure domain, no I/O)**
- `Sources/FyluroCore/ImportPathScheme.swift`
  - Add `parseReceiptPathSchemeString(_:)` to reconstruct `ImportPathScheme` from v1 canonical strings.
  - Add a readable display formatter for UI and CLI messages.
- New `Sources/FyluroCore/ArchivePathSchemeEvidence.swift`
  - Add `ReceiptSchemeEvidence`, `ArchivePathSchemeResolution`, and `PathSchemePreflightDecision`.
  - Add `ReceiptPathSchemeParser` that parses bytes (no file paths).
  - Add `ArchivePathSchemeEvaluator.evaluate(...)` as a pure function.

**`FyluroEngine` (imperative shell)**
- New `Sources/FyluroEngine/ArchivePathSchemeInspector.swift`
  - Read line 1 (`SESSION_STARTED`) to sort receipts by `timestamp` descending without assuming sorted UUID filenames.
  - Stop at the first qualifying receipt to limit HDD head seeks (`ROL-6` Section 1).
  - Provide `DestinationReceiptsFingerprint` (directory modification time and `.ndjson` count) for fast cache validation.
- `Sources/FyluroEngine/IngestRequest.swift`
  - Add `allowPathSchemeChange: Bool = false`.
- `Sources/FyluroEngine/IngestSession.swift`
  - Extend `IngestPreflightError` with `.pathSchemeMismatch` and `.unreadableReceipts`.
  - Run the preflight check after overlap validation and before `ReceiptWriter` creation.
- `Sources/FyluroEngine/IngestSessionTypes.swift`, `Sources/FyluroEngine/IngestPipelinePhases.swift`, `Sources/FyluroEngine/IngestSummaryBuilder.swift`
  - Add additive receipt fields: `path_scheme_override`, `previous_path_scheme`, `path_scheme_mismatch`, and `archive_path_scheme`.

**`fyluro` (CLI)**
- `Sources/fyluro/main.swift`
  - Add `--allow-path-scheme-change` flag.
- `Sources/fyluro/CLIIngestOrchestrator.swift`
  - Pass `allowPathSchemeChange` to `IngestRequest`.
  - Format preflight errors with both schemes and override/matching flags.
  - Print a stderr warning on dry-run mismatch.

**`fyluroLauncher` (App)**
- New `Sources/fyluroLauncher/LauncherDestinationPathSchemeCache.swift`
  - Store local plist in `~/Library/Application Support/Fyluro/DestinationPathSchemeCache.plist`.
  - Add `FYLURO_DESTINATION_SCHEME_CACHE_PATH` test seam.
  - Isolate cache path under `LauncherDevHooks`.
- `Sources/fyluroLauncher/LauncherSupportTypes.swift`
  - Add `LauncherDestinationPathSchemeState` and `PathSchemeMismatchResolution`.
- `Sources/fyluroLauncher/LauncherViewModel.swift`, `LauncherViewModelActions.swift`, `LauncherViewModelIngest.swift`, `LauncherViewModelPresentation.swift`
  - Trigger check on destination or Settings scheme change.
  - Gate `isImportReady` on scheme check state.
  - Apply per-run scheme or override flag in `ingestRequest()`.
  - Refresh cache after qualifying real runs.
- `Sources/fyluroLauncher/LauncherSetupViews.swift`, `LauncherAccessibilityID.swift`
  - Show inline `NoticeBanner` in `LauncherSetupRoutePanel`.
  - Add safe primary action, guarded override action, and stable accessibility identifiers.

**Spec, ADR, and docs**
- `docs/ROL-6-spec-and-invariants.md` (Sections 9, 10, 11, 12).
- `docs/decisions/010-path-scheme-mismatch-preflight-and-cache.md` and `docs/decisions.md`.
- Sibling `fyluro-site` (`content/docs/`) follow-up after behavior ships.

### States and transitions (`LauncherDestinationPathSchemeState`)

- `.unchecked` -> `.checking` (valid destination selected).
- `.checking` -> `.compatible` (no qualifying receipts, or scheme matches Settings).
- `.checking` -> `.mismatch(archiveScheme, parsedArchiveScheme, chosenScheme, historyContainsMultipleSchemes, resolution: .pending)` (blocks **Import**).
- `.checking` -> `.unreadableReceipts(unreadableFiles, overrideAccepted: false)` (blocks **Import**).
- `.mismatch(..., .pending)` -> `.mismatch(..., .useArchiveScheme(scheme))` (user picks safe primary; enables **Import**; Settings unchanged).
- `.mismatch(..., .pending)` -> `.mismatch(..., .keepSettingsScheme)` (user picks guarded override; enables **Import**; sets `allowPathSchemeChange = true`).
- `.mismatch(..., .useArchiveScheme | .keepSettingsScheme)` -> `.mismatch(..., .pending)` (user resets choice).
- `.unreadableReceipts(..., false)` -> `.unreadableReceipts(..., true)` (user accepts override; enables **Import**).
- Any state -> `.unchecked` -> re-check (destination changes, Settings scheme changes, or run resets).

### Invariants

- **`I-1`:** Source card stays read-only. Preflight reads only destination receipts.
- **`I-2`:** Guard protects path-scoped duplicate detection against accidental scheme drift.
- **`I-6`:** Blocked real runs stop before session start, so no receipt is required. Override and dry-run runs record mismatch fields in the receipt.
- **`I-7`:** Aborted runs with `committed > 0` count as archive evidence because committed files stay in the library.
- **`I-9`:** Local plist cache lives in Application Support, not on the destination drive. Blocked runs write nothing to disk.
- **`I-10`:** Chosen per-run scheme and override flag are snapshotted at run start and never change during the run.

### Vertical slices (one commit per slice)

1. **Slice 1 (Spec + Core + Engine):** `ADR-010`, `ROL-6` update, `FyluroCore` parser/evaluator, `FyluroEngine` inspector, preflight check, receipt fields, core unit tests, and `IngestSimulationTests`.
2. **Slice 2 (CLI):** `--allow-path-scheme-change` flag, mismatch error and dry-run stderr warning, and CLI E2E test script.
3. **Slice 3 (App):** Local plist cache, `LauncherDestinationPathSchemeState`, Setup inline gated notice, AX IDs, cache unit tests, `LauncherAppE2E*`, and HIG tests.

### Test plan

- **`Tests/fyluroTests/`:**
  - Fixed-seed round-trip property tests for `ImportPathScheme.parseReceiptPathSchemeString(_:)`.
  - Pure evaluator matrix tests covering resolution, `dryRun`, override flag, aborted runs, crashed runs, reruns, and empty-card runs.
- **`Tests/FyluroEngineTests/IngestSimulationTests.swift`:**
  - Blocked real run writes zero receipts and zero staging folders (`I-9`).
  - Override run records `path_scheme_override`, `previous_path_scheme`, and updates the latest qualifying scheme.
  - Dry run warns and proceeds without updating the latest qualifying scheme.
  - Crashed-with-commit counts as evidence; crashed-before-commit does not.
  - Unreadable `.ndjson` receipt blocks instead of acting as empty.
- **CLI E2E script:**
  - Blocked real run exits non-zero with zero writes.
  - `--dry-run` warns and exits `0`.
  - `--allow-path-scheme-change` succeeds and exits `0`.
- **`Tests/fyluroLauncherTests/`:**
  - Plist cache unit tests (volume UUID + relative path keying, fingerprint hit and invalidation, deleted or corrupt recovery).
  - `LauncherAppE2E*` Setup gating tests and confirmation that global Settings stay unchanged.
  - HIG and accessibility identifier tests (`--with-hig`).

### Settled CLI flag decision (2026-12-26)

In `Sources/fyluro/main.swift`, Slice 2 will unhide `--path-chronological`, `--path-no-camera`, and `--path-split-raw` in `--help` so the CLI mismatch error can show exact matching flags.
