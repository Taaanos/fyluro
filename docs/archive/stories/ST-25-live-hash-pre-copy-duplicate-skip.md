# ST-25: Live-hash pre-copy duplicate skip (incremental ingest)

**Status:** `done` (2026-12-27; Slices 1, 1.5, 2, 3, and 4 complete)
**Updated:** 2026-12-27 (decisions confirmed, `ADR-012` and `ROL-6` updated, Plan Handshake approved)
**Raised:** 2026-12-27 · **Type:** Behavior and performance change
**Related:** `I-1` to `I-10`, [ROL-6-spec-and-invariants.md](../../ROL-6-spec-and-invariants.md) (Sections 1, 3, 5, 7, 8, 9, 10, 11, 12), [001-no-verification-opt-out.md](../../decisions/001-no-verification-opt-out.md), [005-hardware-verification-cache-bypass.md](../../decisions/005-hardware-verification-cache-bypass.md), [008-single-parallel-copy-stream-in-app.md](../../decisions/008-single-parallel-copy-stream-in-app.md), [009-functional-core-ratchet-compliance.md](../../decisions/009-functional-core-ratchet-compliance.md), [010-path-scheme-mismatch-preflight-and-cache.md](../../decisions/010-path-scheme-mismatch-preflight-and-cache.md), [012-live-hash-pre-copy-duplicate-skip.md](../../decisions/012-live-hash-pre-copy-duplicate-skip.md), [bugs.md](../bugs.md) (`KI-10`, `KI-12`, `KI-16`), [incremental-speed-and-integrity-options.md](incremental-speed-and-integrity-options.md) (`ST-19`), `ST-26`.

## Why this story exists

Some users keep weeks of media on one large camera card (for example, 512 GB) as a second backup.
Each day they ingest about 30 GB of new files into the same destination library.

Today, [IngestPreparationService.swift](../../../Sources/FyluroCore/IngestPreparationService.swift) passes `existingFinalFiles: [:]` to [DestinationPathPlanner.swift](../../../Sources/FyluroCore/DestinationPathPlanner.swift).
The planner marks every file as `stage_and_commit`.
Duplicate checks run only at commit time, inside [StagingCommitEngine.swift](../../../Sources/FyluroEngine/StagingCommitEngine.swift).

On Day 15 (420 GB already in the library, 30 GB new), Fyluro does unnecessary writes and requires excessive free space:

| Metric | Today | With live-hash pre-copy skip | Change |
| :--- | :--- | :--- | :--- |
| Staging writes (SSD wear) | 450 GB | 30 GB | -93% |
| Required free space (+5%) | 472.5 GB | 31.5 GB | -93% |
| Destination reads | 870 GB | 450 GB (420 check + 30 verify) | -48% |
| Total destination I/O | 1,320 GB | 480 GB | -64% |
| Source card reads | 450 GB | 450 GB | Same |

**Wall-clock speedup depends on the bottleneck.**
When a slow card reader (for example, 90 MB/s UHS-I SD) writes to a fast SSD, reading 420 GB from the card still dominates runtime.
The guaranteed gains on every drive are -93% staging writes (SSD wear), -93% required free space, and -64% destination I/O.

## Core design

This design preserves `I-1` to `I-10` with zero loss of integrity (`ADR-012`).

1. Scan the source card and compute each file's **untruncated base final directory and filename** in [DestinationPathPlanner.swift](../../../Sources/FyluroCore/DestinationPathPlanner.swift).
   Resolve folder casing with [MediaTypeDirectoryResolver.swift](../../../Sources/FyluroCore/MediaTypeDirectoryResolver.swift) before any collision suffixing.
2. Group probes by destination leaf directory to improve HDD locality.
   Cache verified directory file descriptors in a bounded LRU (16 to 32 FDs) and close them when `plan` ends.
   Keep `DestinationPathPlanner` input order unchanged so collision suffixes stay deterministic.
3. Walk the base path and its `-1`, `-2` suffix chain with [CollisionFilenameBuilder.swift](../../../Sources/FyluroCore/CollisionFilenameBuilder.swift) (`KI-12` 255-byte limit, capped at `100_000`).
   Use a shared `SafeDestinationFileOpener` (`O_NOFOLLOW`, `O_NONBLOCK`, `S_IFREG`, `KI-16` `/private` containment, and `F_NOCACHE`) extracted from [StagingCommitEngine.swift](../../../Sources/FyluroEngine/StagingCommitEngine.swift).
   Stop at the first missing slot.
   Record different-size or non-regular occupied slots (for example, directories) with `nil` hash so the planner advances past them.
4. Before `openat` or `read` on an existing library file, check `st_flags & SF_DATALESS` on `fstatat` metadata.
   Fail fast in `plan` (CLI exit code `4`) on cloud-evicted files instead of triggering silent downloads.
5. Open matching-size source files with `O_RDONLY | O_NOFOLLOW | O_NONBLOCK`.
   Verify `S_IFREG` and `st_size == candidate.sizeBytes`, abort in `plan` on mismatch, symlink, or read error, and clear `O_NONBLOCK`.
6. Run a **64 KiB head-probe** first and cache the source 64 KiB slice across suffix-chain checks.
   If the first 64 KiB differs, return mismatch immediately.
   Never use the head-probe to accept a duplicate (`I-5`).
7. When byte size and first 64 KiB match, compute full live SHA-256 hashes to EOF on both files (`I-5`).
   Verify exact byte count and SHA-256 digest match.
   - Set `F_NOCACHE` on the existing library file when `hardwareVerification` is `true`.
     Ignore `ENOTSUP`, `EINVAL`, and `ENOTTY` using [StagingCopyEngine.swift](../../../Sources/FyluroEngine/StagingCopyEngine.swift) `disableOSCache` semantics.
   - Check whether source and destination share one physical disk (`st_dev` and IOKit/BSD whole-disk parent).
   - **Same physical disk:** Stream source to EOF sequentially, then stream the existing library file to EOF sequentially (`ROL-6` Section 1, `ADR-008`).
   - **Different physical disks:** Run two independent, non-lockstep sequential readers with 2 to 4 MiB buffers.
   - Cache computed hashes during `plan` by `(st_dev, st_ino)` for library files and by source path for source files.
8. Separate **existing library occupancy** from **same-batch occupancy** in [DestinationPathPlanner.swift](../../../Sources/FyluroCore/DestinationPathPlanner.swift).
   Mark `duplicate_not_copied` **only** against already-existing library files, never against an uncommitted file from the same batch.
   Exclude confirmed duplicates from [DestinationSpaceChecker.swift](../../../Sources/FyluroEngine/DestinationSpaceChecker.swift).
9. Record `(st_dev, st_ino, st_size, st_mtimespec)` for each plan-skipped library file.
   Before `finalize`, run one `fstatat` re-check per skipped file and abort if a file disappeared or changed during the run.
10. Apply one shared `FilmModeEligibility` rule in both `plan` and `commit` (Option A): disable duplicate matching only for writable Film Mode photo formats (JPEG, TIFF, HEIC, PNG).
    Unmodified RAW photos and photo sidecars deduplicate normally.
11. If hashes differ, run the normal stage, flush, verify, and `-1` suffix commit pipeline (`I-3`, `I-5`).

## Confirmed decisions (2026-12-27)

1. **Q1 (confirmed):** Keep the 6 fixed phases (`scan`, `plan`, `copy`, `verify`, `commit`, `finalize`).
   Emit live `PLAN_PROGRESS` / `planProgress` events in Slice 2 with periodic receipt flushes (`ADR-003`).
   Fix [LauncherViewModelPresentation.swift](../../../Sources/fyluroLauncher/LauncherViewModelPresentation.swift) and [LauncherImportPresentationCore.swift](../../../Sources/fyluroLauncher/LauncherImportPresentationCore.swift) denominators and band rescaling in Slice 3.
2. **Q2 (confirmed):** Run live-hash duplicate checks during `--dry-run` with live `stderr` progress (clean `--json` stdout) and CLI `--help` documentation.
   Keep `Fyluro.app` scan-on-launch metadata-only.
   Add a non-blocking `stat()` space estimate in [LauncherViewModelActions.swift](../../../Sources/fyluroLauncher/LauncherViewModelActions.swift).
   Remove duplicate unsafe `FileHandle` hashing from [LauncherPlannedFolderTreeBuilder.swift](../../../Sources/fyluroLauncher/LauncherPlannedFolderTreeBuilder.swift).
3. **Q3 (confirmed):** Use a 64 KiB head-probe plus physical-disk check (sequential on same physical disk; independent 2 to 4 MiB readers on separate disks) plus leaf-directory grouping.
   Set `F_NOCACHE` on library reads when `hardwareVerification` is `true`.
   Benchmark `F_NOCACHE` on source card reads separately before enabling it.
4. **Q4 (confirmed — Option A):** Disable duplicate matching in both `plan` and `commit` for writable Film Mode photo formats only (JPEG, TIFF, HEIC, PNG).
   Unmodified RAW photos and photo sidecars deduplicate normally (`ROL-6` `I-4` updated).
5. **Order (confirmed — Choice A):** Keep `I-3` strict `plan`-before-`copy` order.
6. **TOCTOU and `SF_DATALESS` (confirmed):** Add the end-of-run `fstatat` re-check for plan-skipped duplicates before `finalize`, and fail fast in `plan` on `SF_DATALESS` destination files.
7. **Slice 1.5 fixes (confirmed):** Apply all 4 latent receipt, conflict, occupancy, and opener fixes before Slice 2.

## Plan Handshake (approved 2026-12-27)

- **Affected modules:** `FyluroCore`, `FyluroEngine`, `fyluro`, `fyluroLauncher`.
- **States and transitions:**
  - Keep fixed 6-phase pipeline: `scan -> plan -> copy -> verify -> commit -> finalize`.
  - Add additive `IngestEvent.planProgress` and receipt event `PLAN_PROGRESS`.
  - Split `DestinationPathPlanner` occupancy into `existingLibrary` and `inBatch`.
  - Add `StagingCommitEngine.FileJob.skipDuplicateCheck`.
  - Add `plan` failure transitions (CLI exit code `4`) for source/destination symlinks, size changes, `SF_DATALESS`, read errors, and cancellation.
  - Add pre-`finalize` `fstatat` TOCTOU re-check failure transition when a plan-skipped file disappeared or changed.
- **Invariants:** `I-1`, `I-2`, `I-3`, `I-4`, `I-5`, `I-6`, `I-7`, `I-8`, `I-9`, `I-10`.
- **Key files per slice:**
  - **Slice 1.5:** `FyluroCore` (`DestinationPathPlanner.swift`, `ArchivePathSchemeEvidence.swift`, `PDFReceiptReportBuilder.swift`, new `FilmModeEligibility.swift`), `FyluroEngine` (new `SafeDestinationFileOpener.swift`, `StagingCommitEngine.swift`, `IngestPipelinePhases.swift`, `IngestReceiptEvents.swift`, `IngestSummaryBuilder.swift`).
  - **Slice 2:** `FyluroEngine` (pre-copy duplicate checker, `DestinationMediumDetector.swift`, `IngestEvent.swift`, `IngestPipelinePhases.swift`, `IngestFinalization.swift`, `IngestSession.swift`), `fyluro` (`CLIIngestOrchestrator.swift`, `main.swift`).
  - **Slice 3:** `fyluroLauncher` (`LauncherViewModelPresentation.swift`, `LauncherImportPresentationCore.swift`, `LauncherViewModelActions.swift`, `LauncherPlannedFolderTreeBuilder.swift`, `LauncherThroughputTracker.swift`, `LauncherViewModelIngest.swift`), `FyluroCore` (`PDFReceiptReportBuilder.swift`).
  - **Slice 4 (optional):** `FyluroEngine` receipt lookup on same-size mismatch for `LIBRARY_FILE_HASH_CHANGED` warning.
- **Verification and tests:**
  - `FyluroCore` property tests: `existingLibrary` vs. `inBatch` occupancy separation, `FilmModeEligibility`.
  - `IngestSimulationTests`: fresh card, full rerun, mixed incremental, space relief, same-size collision, Pass-1 suffix trap, within-card collision, bit-rot, non-regular entry, zero-byte file, `SF_DATALESS`, TOCTOU re-check failure, Film Mode writable photo vs. RAW vs. sidecar, `conflicts_renamed` tracking, `ArchivePathSchemeEvidence` crash/abort rules, cancellation during `plan`, and `--dry-run`.
  - E2E scripts: Unicode NFC/NFD, symlink rejection (exit code `4`), `--dry-run` truthfulness and clean JSON stdout.
  - Per commit: `scripts/test-quiet.sh --tier t1` and `scripts/check-architecture.sh` (add `--with-hig` in Slice 3).

## Lessons adopted from pro offload tools

1. **Record verified hashes and separate byte totals (ASC MHL + OffShoot):**
   Log matched SHA-256 and `duplicate_of_path` on `DUPLICATE_SKIPPED`.
   Track `bytes_checked_existing` separately from `bytes_copied_new` in `SUMMARY` and PDF receipts.
2. **Show live progress, throughput, and ETA during `plan` (ShotPut Pro / YoYotta / `rsync --checksum`):**
   Show live checking progress and throughput in `Fyluro.app`, and write `--dry-run` progress to `stderr`.
   Rescale UI progress bar bands once `bytesToCopy` is known.
3. **Gate corruption warnings on prior receipts (Slice 4):**
   On a same-size mismatch, compute `H_disk` and check prior `_ingest_receipts/*.ndjson` for `finalPath`.
   Emit `LIBRARY_FILE_HASH_CHANGED` **only** when `H_receipt != H_disk`.
   Never use receipts to skip verification (`I-5`).
4. **Use a non-blocking free-space estimate on Setup (Rapid Photo Downloader):**
   Run a fast `stat()`-only path-and-size check on Setup so limited free space does not block the Import button.
   Keep the engine's post-hash `DestinationSpaceChecker` authoritative (`I-5`).
5. **Enable standalone read-only archive verification later:**
   Tracked separately as `ST-26`.

## Approaches rejected (do not pursue)

- **Receipt or ledger skip:** Violates `I-5` and `ADR-001`.
- **Metadata-only skip (`size + mtime`):** Violates `I-5` and `ADR-001`.
- **Skipping staging (`I-3`):** Violates `I-3` and `I-7`.
- **Per-folder `.mhl` manifests beside media:** Violates `I-9`.
- **Per-chunk lockstep concurrent reads:** Slow SD cards stall uncached HDD reads.

## Latent bugs in existing plumbing (Slice 1.5 scope)

- **`conflicts_renamed` drop and double-count:**
  [IngestPipelinePhases.swift](../../../Sources/FyluroEngine/IngestPipelinePhases.swift) increments `conflictsRenamed` in `plan`.
  [StagingCommitEngine.swift](../../../Sources/FyluroEngine/StagingCommitEngine.swift) returns `collisionSuffix: nil` when a planned `-1` path does not exist yet.
  [IngestSummaryBuilder.swift](../../../Sources/FyluroEngine/IngestSummaryBuilder.swift) prefers commit results, dropping the rename from `per_file_outcomes`, `FILE_COMMITTED`, and [PDFReceiptReportBuilder.swift](../../../Sources/FyluroCore/PDFReceiptReportBuilder.swift).
  Commit-time races increment `conflictsRenamed` twice in [IngestReceiptEvents.swift](../../../Sources/FyluroEngine/IngestReceiptEvents.swift).
- **Plan-time `FILE_COMMITTED` breaks crash evidence (`I-6`, `ADR-010`):**
  [IngestPipelinePhases.swift](../../../Sources/FyluroEngine/IngestPipelinePhases.swift) emits `FILE_COMMITTED` (`phase: .plan`, `executed: false`) for plan-time duplicates.
  [ArchivePathSchemeEvidence.swift](../../../Sources/FyluroCore/ArchivePathSchemeEvidence.swift) treats any crashed receipt with `FILE_COMMITTED` as `crashedWithCommit = true`.
  Its `summaryImpact` also counts `duplicate_not_copied > 0` with `committed == 0` on aborted runs.
- **`touched_paths.planned_final_files` includes skipped duplicates:**
  [IngestPipelinePhases.swift](../../../Sources/FyluroEngine/IngestPipelinePhases.swift) adds skipped duplicates to `touched_paths.planned_final_files`.
- **Within-batch duplicate matching:**
  [DestinationPathPlanner.swift](../../../Sources/FyluroCore/DestinationPathPlanner.swift) puts newly planned files into `occupiedByHash`, letting identical uncommitted card files match each other.
- **Film Mode commit-time discrepancy (`I-4`):**
  [StagingCommitEngine.swift](../../../Sources/FyluroEngine/StagingCommitEngine.swift) checks `isDuplicate` before `onBeforeMove`, so existing non-Film-Mode JPEGs can be skipped instead of rewritten.
- **Aborted PDF receipts hide verified duplicates (Slice 3):**
  [PDFReceiptReportBuilder.swift](../../../Sources/FyluroCore/PDFReceiptReportBuilder.swift) prints `"—"` (`"not completed"`) for "Already in library" when a run aborts in `copy`.
- **Duplicate unsafe hashing in `fyluroLauncher` (Slice 3, `ADR-009`):**
  [LauncherPlannedFolderTreeBuilder.swift](../../../Sources/fyluroLauncher/LauncherPlannedFolderTreeBuilder.swift) hashes files with `FileHandle(forReadingFrom:)` without `O_NOFOLLOW`, `O_NONBLOCK`, `F_NOCACHE`, or 255-byte collision support.
- **Setup free-space check blocks valid incremental runs (Slice 3):**
  [LauncherViewModelActions.swift](../../../Sources/fyluroLauncher/LauncherViewModelActions.swift) checks free space against full card `totalBytes`.

## Multi-session delivery slices

### Slice 1 — Decisions, ADR, Spec, and Plan Handshake (done 2026-12-27)
- [x] Confirm Q1 to Q4, order Choice A, TOCTOU `fstatat` re-check, `SF_DATALESS` fail-fast, and Slice 1.5 scope.
- [x] Write [ADR-012](../../decisions/012-live-hash-pre-copy-duplicate-skip.md) and update [ADR-001](../../decisions/001-no-verification-opt-out.md) consequences.
- [x] Update [ROL-6-spec-and-invariants.md](../../ROL-6-spec-and-invariants.md) Sections 3, 5, 7, 8, 9, 10, 11, and 12.
- [x] Record Plan Handshake above.

### Slice 1.5 (prep commit) — Fix latent plan-time plumbing and Film Mode alignment (done 2026-12-27)
- [x] Add `FilmModeEligibility` in `FyluroCore` (Option A: writable JPEG/TIFF/HEIC/PNG only; exclude RAW and sidecars).
- [x] Add `skipDuplicateCheck: Bool` to `StagingCommitEngine.FileJob` so Film Mode writable photos bypass commit-time dedup.
- [x] Fix `conflicts_renamed` tracking across `plan`, `commit`, receipts, summary, and PDF output (preserve `plannedCollisionSuffix`).
- [x] Stop emitting plan-time `FILE_COMMITTED` events.
- [x] Harden `ArchivePathSchemeEvidence` (`phase == "commit"` and `executed == true` for crash evidence; `status == "completed"` for duplicate-only evidence).
- [x] Remove skipped duplicates from `touched_paths.planned_final_files`.
- [x] Separate `existingLibrary` occupancy from `inBatch` occupancy in `DestinationPathPlanner`.
- [x] Extract shared `SafeDestinationFileOpener` (`O_NOFOLLOW`, `O_NONBLOCK`, `S_IFREG`, `KI-16`, `F_NOCACHE`, `SF_DATALESS`) from `StagingCommitEngine`.
- [x] Add focused tests and pass `scripts/test-quiet.sh --tier t1` and `scripts/check-architecture.sh`.

### Slice 2 — Engine live-hash pre-copy duplicate skip and plan progress (`FyluroCore`, `FyluroEngine`, `fyluro`) (done 2026-12-27)
- [x] Implement base-path probing, directory-FD LRU cache, `SF_DATALESS` fail-fast, 64 KiB head-probe, physical-disk check, device-aware streaming, and per-plan hash cache.
- [x] Implement end-of-run `fstatat` TOCTOU re-check before `finalize` for plan-skipped duplicates.
- [x] Emit live `PLAN_PROGRESS` / `planProgress` events in [IngestEvent.swift](../../../Sources/FyluroEngine/IngestEvent.swift) with periodic receipt flushes (`ADR-003`).
- [x] Print live `--dry-run` progress to `stderr` in `fyluro` (keeping `--json` stdout clean) and document runtime impact in CLI `--help`.
- [x] Exclude confirmed duplicates from `DestinationSpaceChecker`.
- [x] Record matched SHA-256 and `duplicate_of_path` on `DUPLICATE_SKIPPED`, and `bytes_checked_existing` in `SUMMARY`.
- [x] Add `IngestSimulationTests` and E2E tests for all listed scenarios.

### Slice 3 — App UI progress, Setup space estimate, and preview cleanup (`fyluroLauncher`, `FyluroCore`) (done 2026-12-27)
- [x] Show live "Checking existing files" progress, throughput, and ETA in `Fyluro.app`.
- [x] Fix `importTotalCount` denominators and rescale progress bar bands when `bytesToCopy` is known.
- [x] Add non-blocking `stat()` space estimate on Setup.
- [x] Remove unsafe live hashing from `LauncherPlannedFolderTreeBuilder.swift`.
- [x] Show verified duplicate counts on aborted PDF receipts.
- [x] Label skipped duplicates as **already in library (hash-verified)** in UI, CLI output, and PDF receipts.

### Slice 4 — Receipt-gated library change warning (done 2026-12-27)
- [x] On a same-size mismatch, compute `H_disk` and query prior `_ingest_receipts/*.ndjson` for `finalPath`.
- [x] Emit a `LIBRARY_FILE_HASH_CHANGED` warning **only** when `H_receipt != H_disk`.
- [x] Never use receipts to skip verification (`I-5`).

## Next step

Story complete. Align sibling `fyluro-site` (`content/docs/`) docs when ready. Standalone archive scrubbing remains tracked in `ST-26`.
