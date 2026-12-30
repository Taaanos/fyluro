# Safety and Optimization Suggestions (2026-12-27)

- **Status:** Partially fixed (`S-1`, `S-2`, `S-3`, `S-5`, `O-1`, `O-2`, `O-3`, `O-4`, `O-5` fixed; `S-6` partial; `S-4` open)
- **Date:** 2026-12-27
- **Scope:** Static code review of `FyluroCore`, `FyluroEngine`, and `fyluroLauncher`

> [!IMPORTANT]
> Every item in this document is a suggestion from a static code review.
> None of these items is approved for implementation yet.
> Verify each item against current code, [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md), and tests before you make any change.
> Check whether an item needs a spec update or Plan Handshake approval before you write code.
> Follow the priority order in [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md) Section 1: data integrity (`I-1` to `I-10`), storage medium safety, then raw speed.

## Summary

| ID | Category | Suggestion | Status | Invariants / Spec | Spec update needed? |
| --- | --- | --- | --- | --- | --- |
| [S-1](#s-1-extend-o_nofollow-containment-to-staging-receipts-pdf-export-and-cleanup) | Safety | Extend `O_NOFOLLOW` containment to staging, receipts, PDF export, and cleanup | `fixed` | `I-9` | No |
| [S-2](#s-2-harden-the-cross-volume-commit-fallback) | Safety | Harden the cross-volume commit fallback | `fixed` | `I-2`, `I-5`, `I-7`, `ROL-6` §11 | Yes (updated) |
| [S-3](#s-3-close-the-f_nocache-and-f_fullfsync-fallback-gap-in-hardware-verification) | Safety | Close the `F_NOCACHE` and `F_FULLFSYNC` fallback gap in hardware verification | `fixed` | `I-5`, `ADR-005`, `ROL-6` §8 | Yes (updated) |
| [S-4](#s-4-apply-source-dates-before-the-atomic-rename-ki-3) | Safety | Apply source dates before the atomic rename (`KI-3`) | `unverified suggestion` | `I-2`, `I-7`, `I-8` | No (check first) |
| [S-5](#s-5-guard-app-termination-during-active-runs-and-prevent-concurrent-ingests) | Safety | Guard app termination during active runs and prevent concurrent ingests | `fixed` | `I-6`, `I-7`, `I-9` | Yes (updated) |
| [S-6](#s-6-guard-preflight-receipt-reads-and-tighten-film-mode-temp-writes-ki-15) | Safety | Guard preflight receipt reads and tighten Film Mode temp writes (`KI-15`) | `partial` | `I-4`, `I-9`, `ROL-6` §3, §5, §10 | Maybe (for re-hash) |
| [O-1](#o-1-stream-receipts-in-archivepathschemeinspector) | Optimization | Stream receipts in `ArchivePathSchemeInspector` | `fixed` | `I-9`, `ADR-010`, `ROL-6` §11 | No |
| [O-2](#o-2-cache-open-directory-descriptors-in-stagingcommitengine) | Optimization | Cache open directory descriptors in `StagingCommitEngine` | `fixed` | `I-2`, `I-9`, `ROL-6` §7 | No |
| [O-3](#o-3-reuse-io-buffers-and-preallocate-large-staging-files) | Optimization | Reuse I/O buffers and preallocate large staging files | `fixed` | `I-3`, `I-5`, `I-7`, `I-9`, `ROL-6` §1 | No |
| [O-4](#o-4-make-source-scans-cancellable-per-file-ki-5) | Optimization | Make source scans cancellable per file (`KI-5`) | `fixed` | `I-1`, `I-6`, `I-7`, `ROL-6` §9 | Yes (updated) |
| [O-5](#o-5-finish-remaining-low-risk-scan-and-ui-hot-path-wins) | Optimization | Finish remaining low-risk scan and UI hot-path wins | `fixed` | `performance-audit` docs | No |

---

## Safety Suggestions (Unverified)

### S-1. Extend `O_NOFOLLOW` containment to staging, receipts, PDF export, and cleanup

- **Status:** `fixed` (2026-12-28, commit `eb0071d`)
- **Invariants / References:** `I-9`
- **Files:**
  - [SafeDestinationFileOpener.swift](../../Sources/FyluroEngine/SafeDestinationFileOpener.swift)
  - [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift)
  - [ReceiptWriter.swift](../../Sources/FyluroEngine/ReceiptWriter.swift)
  - [PDFReceiptExporter.swift](../../Sources/FyluroEngine/PDFReceiptExporter.swift)
  - [StagingSessionCleanup.swift](../../Sources/FyluroEngine/StagingSessionCleanup.swift)
- **Observation:** `SafeDestinationFileOpener` guards final library writes and duplicate probes. Staging copy and verify, receipt open, PDF export, and staging cleanup bypass it.
- **Suggested direction:** Route staging, receipt, PDF temp-write, and staging cleanup operations through `SafeDestinationFileOpener`. Use `O_CREAT | O_EXCL | O_NOFOLLOW` and `renameatx_np(..., RENAME_EXCL)` where applicable.
- **Verify before changing:**
  - Confirm that current code still bypasses `SafeDestinationFileOpener` in all four places.
  - Confirm that the sandboxed temp-fallback receipt path still works.
  - Confirm that existing symlink and write-audit tests cover the edge cases.

### S-2. Harden the cross-volume commit fallback

- **Status:** `fixed` (2026-12-28, commit `3f139ee`)
- **Invariants / References:** `I-2`, `I-5`, `I-7`, [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md) Section 11
- **Files:**
  - [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift) (`copyAcrossVolumesNoFollow`)
- **Observation:** The cross-volume fallback copies staging to final and immediately unlinks staging. It does not check `close(destFD) == 0`, does not flush or re-verify the copied file, and lacks `EINTR` retries.
- **Suggested direction:** Retry `EINTR` on read and write calls. Flush and check `close(destFD) == 0`. Run `F_NOCACHE` read-back SHA-256 verification on the copied file. Unlink staging last.
- **Verify before changing:**
  - Confirm cross-volume commit behavior in `StagingCommitEngineTests`.
  - Check whether `ROL-6` Section 11 needs wording updates.
  - Check failure handling on simulated `EXDEV`, write errors, and close errors.

### S-3. Close the `F_NOCACHE` and `F_FULLFSYNC` fallback gap in hardware verification

- **Status:** `fixed` (2026-12-28, commit `38c4cfb`)
- **Invariants / References:** `I-5`, [ADR-005](../decisions/005-hardware-verification-cache-bypass.md), [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md) Section 8
- **Files:**
  - [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift) (`FileDescriptorHooks`, `flushStagingVolume`)
- **Observation:** Pass 1 calls `F_FULLFSYNC` on only the last staged file. It treats `ENOTSUP`, `EINVAL`, and `ENOTTY` for `F_NOCACHE` as success, and falls back to `fsync` on one file.
- **Suggested direction:** Track whether `F_NOCACHE` and `F_FULLFSYNC` succeeded. If `F_FULLFSYNC` falls back to `fsync` or `F_NOCACHE` is unsupported, call `fsync` on every staged file from Pass 1. Record degraded hardware verification in the receipt.
- **Verify before changing:**
  - Check `ADR-005` and `ROL-6` Section 8 for contract limits.
  - Verify macOS kernel behavior for `F_FULLFSYNC` and `F_NOCACHE` on APFS, exFAT, and SMB volumes.
  - Confirm owner approval before adding any receipt field.

### S-4. Apply source dates before the atomic rename (`KI-3`)

- **Status:** `unverified suggestion`
- **Invariants / References:** `I-2`, `I-7`, `I-8`, `KI-3` in [bugs.md](../work/bugs.md)
- **Files:**
  - [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift) (`commitSingle`, `applySourceDates`)
- **Observation:** `applySourceDates` runs after `moveStagingToFinal`. A modification-date failure leaves an unrecorded file in the library.
- **Suggested direction:** Apply source `mtime` and `creationDate` to the staged file before same-volume `renameatx_np`. On cross-volume fallback, apply dates before unlinking staging.
- **Verify before changing:**
  - Verify on APFS, HFS+, and exFAT that `renameatx_np` preserves both `mtime` and birth time.
  - Check whether Film Mode EXIF rewrite (`ImageIOPhotoMetadataWriter`) resets timestamps right before the move.

### S-5. Guard app termination during active runs and prevent concurrent ingests

- **Status:** `fixed` (2026-12-28, commit `117c058`)
- **Invariants / References:** `I-6`, `I-7`, `I-9`
- **Files:**
  - [LauncherWindowCoordinator.swift](../../Sources/fyluroLauncher/LauncherWindowCoordinator.swift) (`FyluroAppDelegate`)
  - [IngestSession.swift](../../Sources/FyluroEngine/IngestSession.swift)
- **Observation:** `FyluroAppDelegate` has no `applicationShouldTerminate(_:)` or window-close guard during active runs. `IngestSession` has no local advisory lock to prevent concurrent app and CLI writes to the same destination.
- **Suggested direction:** Add a quit and close confirmation prompt in `Fyluro.app` while an import runs. Add a local advisory lock keyed by canonical destination path, stored off the destination drive (`I-9`).
- **Verify before changing:**
  - Confirm macOS HIG alert wording for quit confirmation.
  - Confirm App Sandbox compatibility for local lock files.
  - Check whether `LauncherAppE2E` UI tests quit the app programmatically during runs.

### S-6. Guard preflight receipt reads and tighten Film Mode temp writes (`KI-15`)

- **Status:** `partial` (2026-12-29: safe receipt reads in `aeccea0`; fixed-length Film Mode temp name `KI-15` in `b63d370`; post-rewrite SHA-256 evaluation remains open)
- **Invariants / References:** `I-4`, `I-9`, `KI-15` in [bugs.md](../work/bugs.md), [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md) Sections 3, 5, and 10
- **Files:**
  - [ArchivePathSchemeInspector.swift](../../Sources/FyluroEngine/ArchivePathSchemeInspector.swift)
  - [ImageIOPhotoMetadataWriter.swift](../../Sources/FyluroCore/ImageIOPhotoMetadataWriter.swift)
- **Observation:** `ArchivePathSchemeInspector` reads receipts without `O_NOFOLLOW` or `SF_DATALESS` checks. `ImageIOPhotoMetadataWriter` uses `.<filename>.filmmode-tmp`, which hits the 255-byte limit on long names, and does not re-hash rewritten bytes.
- **Suggested direction:** Use `SafeDestinationFileOpener` in `ArchivePathSchemeInspector`. Switch the Film Mode temp name to `.fyluro-filmmode-<uuid>.tmp`. Evaluate recording post-rewrite SHA-256 in the receipt.
- **Verify before changing:**
  - Confirm `ArchivePathSchemeInspector` tests and `SF_DATALESS` handling.
  - Confirm whether re-hashing Film Mode files requires updates to `ROL-6` Section 3 (`I-4`) and Section 10.

---

## Optimization Suggestions (Unverified)

### O-1. Stream receipts in `ArchivePathSchemeInspector`

- **Status:** `fixed` (2026-12-28)
- **Invariants / References:** `I-9`, [ADR-010](../decisions/010-path-scheme-mismatch-preflight-and-cache.md), [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md) Section 11
- **Files:**
  - [ReceiptBodyStreamParser.swift](../../Sources/FyluroCore/ReceiptBodyStreamParser.swift)
  - [ArchivePathSchemeEvidence.swift](../../Sources/FyluroCore/ArchivePathSchemeEvidence.swift)
  - [ArchivePathSchemeInspector.swift](../../Sources/FyluroEngine/ArchivePathSchemeInspector.swift)
  - [ArchivePathSchemeEvidenceTests.swift](../../Tests/fyluroTests/ArchivePathSchemeEvidenceTests.swift)
  - [IngestSimulationTests.swift](../../Tests/FyluroEngineTests/IngestSimulationTests.swift)
- **Resolution:** Replaced `Data(contentsOf:)` and `JSONSerialization` body parsing with a pure, constant-memory streaming parser (`ReceiptBodyStreamParser`) fed by a reused 64 KiB POSIX `read` loop. A 64 KiB tail read was rejected because `SUMMARY` exceeds 64 KiB above ~100 files and skipping middle lines would weaken corrupt-receipt detection (`ROL-6` Section 11). `ArchiveReceiptHashLookup.swift` already streams receipts and needed no change.
- **Measured impact (release `fyluro` preflight on synthetic receipts):**
  - 1,000 files (4.15 MiB): 0.05 s / 22.2 MB peak memory -> 0.02 s / 4.49 MB peak memory.
  - 5,000 files (20.75 MiB): 0.23 s / 93.3 MB peak memory -> 0.05 s / 4.47 MB peak memory.
  - 10,000 files (41.50 MiB): 0.42 s / 183.0 MB peak memory -> 0.08 s / 4.46 MB peak memory.

### O-2. Cache open directory descriptors in `StagingCommitEngine`

- **Status:** `fixed` (2026-12-29)
- **Invariants / References:** `I-2`, `I-9`, [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md) Section 7
- **Files:**
  - [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift)
  - [PreCopyDuplicateChecker.swift](../../Sources/FyluroEngine/PreCopyDuplicateChecker.swift)
  - [StagingCommitEngineTests.swift](../../Tests/FyluroEngineTests/StagingCommitEngineTests.swift)
  - [PreCopyDuplicateCheckerTests.swift](../../Tests/FyluroEngineTests/PreCopyDuplicateCheckerTests.swift)
- **Resolution:** Added `openOrCreateDirectory` to `DirectoryFDLRUCache` (clearing stale `.missing` entries on directory creation) and wired separate bounded destination and staging caches into `StagingCommitEngine`. Reused cached directory descriptors across staging checks, symlink validation, collision probing, duplicate hashing, directory creation, and atomic moves. Added unit tests for FD bounds, cleanup on success and failure, and same-batch directory creation.

### O-3. Reuse I/O buffers and preallocate large staging files

- **Status:** `fixed` (2026-12-29)
- **Invariants / References:** `I-3`, `I-5`, `I-7`, `I-9`, [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md) Sections 1, 3, 8, and 11
- **Files:**
  - [POSIXFileIO.swift](../../Sources/FyluroEngine/POSIXFileIO.swift)
  - [StreamingSHA256Hasher.swift](../../Sources/FyluroEngine/StreamingSHA256Hasher.swift)
  - [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift)
  - [PreCopyDuplicateChecker.swift](../../Sources/FyluroEngine/PreCopyDuplicateChecker.swift)
  - [EnginePOSIXPrimitivesTests.swift](../../Tests/FyluroEngineTests/EnginePOSIXPrimitivesTests.swift)
  - [StagingCopyEngineTests.swift](../../Tests/FyluroEngineTests/StagingCopyEngineTests.swift)
  - [PreCopyDuplicateCheckerTests.swift](../../Tests/FyluroEngineTests/PreCopyDuplicateCheckerTests.swift)
- **Resolution:** Added thread-safe `ReusableIOBufferPool` (clearing caller references before unlock to prevent Swift Copy-on-Write reallocation) and best-effort `POSIXFileIO.preallocate(_:length:)` using Darwin `F_PREALLOCATE` (`F_ALLOCATECONTIG | F_ALLOCATEALL`, retrying with `F_ALLOCATEALL`, skipping retry on `ENOTSUP`/`EOPNOTSUPP`/`ENOTTY`, and omitting `F_ALLOCATEPERSIST` so `close()` frees unused blocks per `I-7`). Added a buffered `StreamingSHA256Hasher.hashFileDescriptor(_:buffer:...)` overload. Reused one pool across `StagingCopyEngine` Pass 1 (copy) and Pass 2 (verify), and preallocated temporary staging files `>= 4 MiB` without failing unsupported volumes. Reused one lazy head-probe buffer and one streaming buffer pool across `PreCopyDuplicateChecker` probes.
- **Measured impact (release `fyluro` CLI, `/private/tmp` synthetic fixtures):**
  - Unit tests prove buffer reuse drops allocations to 1 buffer per sequential pass (bounded by worker count in parallel) and 0 streaming allocations for files `<= 64 KiB`.
  - Batch A (1,000 × 4 KiB fresh ingest): 10.67 s / 424.2 MB max RSS / 416.6 MB peak footprint / 187.50B instructions / 42.08B cycles -> 10.90 s / 424.3 MB max RSS / 416.7 MB peak footprint / 187.33B instructions / 41.72B cycles. Phases `plan` through `finalize` completed in 383 ms total (`copy`: 5 ms, `verify`: 141 ms, `commit`: 155 ms, `plan`: 65 ms, `finalize`: 17 ms); the remaining ~10.5 s and ~416 MB came from `scan` outside `O-3`.
  - Batch B rerun (100 × 72 KiB duplicate live-hash): 0.18 s / 29.6 MB max RSS / 21.8 MB peak footprint / 2.53B instructions / 0.63B cycles -> 0.17 s / 29.8 MB max RSS / 22.0 MB peak footprint / 2.49B instructions / 0.60B cycles.
  - **User impact:** Eliminates per-file 1–2 MiB buffer allocations during copy, verify, and plan-time duplicate hashing, and reduces disk fragmentation for files `>= 4 MiB` on APFS/HFS+ without changing verification (`I-5`) or failing on exFAT/SMB.

### O-4. Make source scans cancellable per file (`KI-5`)

- **Status:** `fixed` (2026-12-28)
- **Invariants / References:** `I-1`, `I-6`, `I-7`, [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md) Section 9, `KI-5` in [bugs.md](../work/bugs.md), [INV-1-stop-import-latency.md](../investigations/INV-1-stop-import-latency.md)
- **Files:**
  - [SourceScanner.swift](../../Sources/FyluroCore/SourceScanner.swift)
  - [SourceScannerModels.swift](../../Sources/FyluroCore/SourceScannerModels.swift)
  - [IngestPreparationService.swift](../../Sources/FyluroCore/IngestPreparationService.swift)
  - [IngestPipelinePhases.swift](../../Sources/FyluroEngine/IngestPipelinePhases.swift)
  - [IngestFailureContextResolver.swift](../../Sources/FyluroEngine/IngestFailureContextResolver.swift)
  - [LauncherSourceScanning.swift](../../Sources/fyluroLauncher/LauncherSourceScanning.swift)
  - [LauncherViewModelActions.swift](../../Sources/fyluroLauncher/LauncherViewModelActions.swift)
- **Resolution:** Added `SourceScannerError.cancelled`, wired `shouldCancel` through import scans and Setup preview scans, and updated `ROL-6` Section 9 to list scan per file as a cancel boundary.

### O-5. Finish remaining low-risk scan and UI hot-path wins

- **Status:** `fixed` (2026-12-29)
- **Invariants / References:** `I-1`, `I-3`, `I-5`, `I-6`, `I-9`, `I-10`, [performance-audit-2026-07-16.md](performance-audit-2026-07-16.md) (Finding 3), [performance-audit-2026-07-16-part2.md](performance-audit-2026-07-16-part2.md) (Findings B, D, E, F, G, H)
- **Files:**
  - [CameraIdentityLabelNormalizer.swift](../../Sources/FyluroCore/CameraIdentityLabelNormalizer.swift)
  - [SourceScanner.swift](../../Sources/FyluroCore/SourceScanner.swift)
  - [SourceScannerModels.swift](../../Sources/FyluroCore/SourceScannerModels.swift)
  - [SourceScannerMetadataResolver.swift](../../Sources/FyluroCore/SourceScannerMetadataResolver.swift)
  - [AVFoundationVideoMetadataExtractor.swift](../../Sources/FyluroCore/AVFoundationVideoMetadataExtractor.swift)
  - [VideoMetadataFallbackResolver.swift](../../Sources/FyluroCore/VideoMetadataFallbackResolver.swift)
  - [VideoSidecarMetadataExtractor.swift](../../Sources/FyluroCore/VideoSidecarMetadataExtractor.swift)
  - [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift)
  - [PDFReceiptRenderingSupport.swift](../../Sources/FyluroEngine/PDFReceiptRenderingSupport.swift)
  - [StructuredLogger.swift](../../Sources/fyluro/StructuredLogger.swift)
  - [LauncherViewModel.swift](../../Sources/fyluroLauncher/LauncherViewModel.swift)
  - [LauncherViewModelReceiptPipeline.swift](../../Sources/fyluroLauncher/LauncherViewModelReceiptPipeline.swift)
  - [LauncherViewModelIngest.swift](../../Sources/fyluroLauncher/LauncherViewModelIngest.swift)
  - [CameraLabelerTests.swift](../../Tests/fyluroTests/CameraLabelerTests.swift)
  - [SourceScannerTests.swift](../../Tests/fyluroTests/SourceScannerTests.swift)
  - [StagingCopyEngineTests.swift](../../Tests/FyluroEngineTests/StagingCopyEngineTests.swift)
  - [PDFReceiptExporterTests.swift](../../Tests/FyluroEngineTests/PDFReceiptExporterTests.swift)
  - [LauncherImportPresentationTests.swift](../../Tests/fyluroLauncherTests/LauncherImportPresentationTests.swift)
- **Resolution:**
  - Hoisted `NSRegularExpression` patterns to `static let` constants in `StripIPhoneLensVariantSuffixRule` and `StripDJIManufacturerPrefixRule` (Finding B).
  - Kept per-file `CameraInference` values in `SourceScanner.scan` and passed the sorted `CameraCardAssessment` into `ScanSummary` (Finding F).
  - Added a defaulting `VideoMetadataExtracting.extract(from:fallbackMtime:siblingURLs:)` method and threaded `siblingURLCache` into `VideoSidecarMetadataExtractor` (Finding 3).
  - Added a bounded, lease-counted `StagingDirectoryFDLeaseCache` scoped separately to Pass 1 (copy) and Pass 2 (verify) in `StagingCopyEngine` so Pass 2 re-validates directories with `O_NOFOLLOW` (`I-9`, Finding E).
  - Removed unused `receiptPreviewText`, `receiptPreviewLines`, and `appendReceiptLine` from `fyluroLauncher`. Added `updateProgressCounters` and gated unchanged `@Published` writes (Finding G).
  - Replaced per-line `ISO8601DateFormatter()` allocation with `Date().formatted(.iso8601)` in `StructuredLogger` (ST-5 Finding D).
  - Added thread-safe `CTFont` memoization by `(size, weight)` in `PDFReceiptTextRenderer` (ST-5 Finding H).
  - Note: Finding C (`isOpaqueModelCode`) and commit-side directory caching (`O-2`) were already fixed. ST-5 Finding 4 (`EmbeddedVideoMetadataTextParser`) remains parked.
- **Measured impact (release `fyluro` CLI, 1,000 EXIF JPEGs across 2 folders + 20 MP4/XMP video sidecar clips with catalog mapping):**
  - Before (2 runs): 6.02–6.03 s real (3.51–3.52 s sys), 290.4–290.7 MB max RSS, 281.5–281.8 MB peak footprint, 109.38–109.43B instructions retired, 23.95–24.03B cycles (`scan`: 5,243 ms, `plan`: 72 ms, `copy`: 2 ms, `verify`: 10 ms, `commit`: 163 ms, `finalize`: 17 ms).
  - After (2 runs): 5.99–6.23 s real (3.43–3.44 s sys), 290.0–290.1 MB max RSS, 281.2–281.4 MB peak footprint, 107.48–107.55B instructions retired (-1.86B / -1.7%), 23.55–23.59B cycles (-0.40B / -1.7%) (`scan`: 5,307–5,334 ms, `plan`: 72 ms, `copy`: 1 ms, `verify`: 22–27 ms, `commit`: 165–166 ms, `finalize`: 18 ms).
  - Unit tests prove 1 directory listing across multi-clip video sidecar fallback, bounded zero-leak parallel staging FD caching with symlink rejection, 0 `objectWillChange` notifications on unchanged launcher writes and receipt lines, and `CTFont` cache reuse.

---

## Suggested Verification Order

Verify each item against code, spec, and tests before you write any code.

- **Remaining safety items:** `S-4` (`KI-3`, currently deferred in [bugs.md](../work/bugs.md)) and `S-6` post-rewrite Film Mode SHA-256 evaluation.
- **Remaining optimization items:** None (`O-1` to `O-5` are all fixed; `ST-5` Finding 4 remains parked).
