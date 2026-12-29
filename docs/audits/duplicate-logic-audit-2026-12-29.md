# Duplicate Logic Audit (2026-12-29)

- **Status:** Mostly resolved — Slices 1–7 and unused `ImportPathScheme` API cleanup are done; 2 product decisions remain open in [ST-28](../work/stories.md#st-28-duplicate-logic-audit-follow-ups)
- **Date:** 2026-12-29
- **Scope:** Static audit of `FyluroCore`, `FyluroEngine`, `fyluro`, `fyluroLauncher`, `scripts/`, and `Tests/`

This report documents duplicate logic across the Fyluro codebase. It identifies active bugs, safety gaps, behavioral drift, and concrete consolidation steps.

> [!NOTE]
> Follow ADR-009, `I-1` to `I-10`, and the Boy Scout Rule in [AGENTS.md](../../AGENTS.md) when acting on these findings. Keep `fix:` bug fixes separate from `refactor:` cleanups. Do not refactor an invariant guard inside a behavior-change commit.

---

## 1. Executive Summary

The review audited all 4 Swift targets (`FyluroCore`, `FyluroEngine`, `fyluro`, `fyluroLauncher` — 36,253 lines across 137 Swift files), `scripts/`, and all 3 test targets (`fyluroTests`, `FyluroEngineTests`, `fyluroLauncherTests`).

Ten active bugs or behavioral divergences already exist because of duplicated logic:

| # | Issue | Primary Location | Divergent Counterpart | Risk |
| :--- | :--- | :--- | :--- | :--- |
| 1 | Silent bit-rot warning drop in branch 3 of 6 | [PreCopyDuplicateChecker.swift](../../Sources/FyluroEngine/PreCopyDuplicateChecker.swift#L689-L704) | [PreCopyDuplicateChecker.swift](../../Sources/FyluroEngine/PreCopyDuplicateChecker.swift#L612-L631) | Tail-only bit-rot on collision-suffixed library files drops `LIBRARY_FILE_HASH_CHANGED`. |
| 2 | Missing symlink and `SF_DATALESS` checks on receipt reads | [ArchivePathSchemeInspector.swift](../../Sources/FyluroEngine/ArchivePathSchemeInspector.swift#L170-L302) | [ArchiveReceiptHashLookup.swift](../../Sources/FyluroEngine/ArchiveReceiptHashLookup.swift#L71-L139) | Raw `FileManager`/`FileHandle`/`open` risks symlink traversal (`I-9`) and cloud downloads (`ADR-012`). |
| 3 | Missing `EINTR` retry and zero-write guard on sync/append | [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L136-L148), [ReceiptWriter.swift](../../Sources/FyluroEngine/ReceiptWriter.swift#L418-L458) | [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift#L55-L82) | Interrupted sync fails commit (`I-5`) or forces receipt fallback (`I-6`). Missing `bytesWritten == 0` guard risks infinite loop. |
| 4 | Unbounded regex capture in photo text fallback | [ImageIOPhotoMetadataExtractor.swift](../../Sources/FyluroCore/ImageIOPhotoMetadataExtractor.swift#L260-L266) | [EmbeddedVideoMetadataTextParser.swift](../../Sources/FyluroCore/EmbeddedVideoMetadataTextParser.swift#L365-L395) | Missing 128-byte UTF-8 cap and placeholder serial rejection in photo XMP parsing. |
| 5 | CLI auto-detects mounted `.dmg` disk images as SD cards | [VolumeResolver.swift](../../Sources/fyluro/VolumeResolver.swift#L46-L108) | [LauncherVolumeDefaults.swift](../../Sources/fyluroLauncher/LauncherVolumeDefaults.swift#L61), [LauncherVolumeDefaults.swift](../../Sources/fyluroLauncher/LauncherVolumeDefaults.swift#L108-L147) | CLI omits the DiskArbitration disk-image filter used by the app. |
| 6 | DST spring-forward failure in video timestamps | [VideoCreationDateParser.swift](../../Sources/FyluroCore/VideoCreationDateParser.swift#L46-L50) | [ImageIOPhotoMetadataExtractor.swift](../../Sources/FyluroCore/ImageIOPhotoMetadataExtractor.swift#L317-L364) | `DateFormatter` returns `nil` in DST gaps and uses non-`Sendable` `static let` formatters. |
| 7 | PDF receipt fractional-second and `/private` path bugs | [PDFReceiptReportBuilder.swift](../../Sources/FyluroCore/PDFReceiptReportBuilder.swift#L211-L218), [PDFReceiptReportBuilder.swift](../../Sources/FyluroCore/PDFReceiptReportBuilder.swift#L366-L369) | [LibraryReceiptHashEvidence.swift](../../Sources/FyluroCore/LibraryReceiptHashEvidence.swift#L98-L133) | Omits `.withFractionalSeconds` and uses naive `hasPrefix` without KI-16 `/private` stripping. |
| 8 | Missing `XCTestConfigurationFilePath` isolation on Camera Catalog | [LauncherCameraCatalogMemory.swift](../../Sources/fyluroLauncher/LauncherCameraCatalogMemory.swift#L4-L25), [CameraUserCatalog.swift](../../Sources/FyluroCore/CameraUserCatalog.swift#L10-L28) | [LauncherPathTemplatesStore.swift](../../Sources/fyluroLauncher/LauncherPathTemplatesStore.swift#L25), [LauncherDestinationPathSchemeCache.swift](../../Sources/fyluroLauncher/LauncherDestinationPathSchemeCache.swift#L26) | Default test instances can touch the real `~/Library/Application Support/Fyluro/` catalog file. |
| 9 | Missing `hdiutil create` retry in Unicode E2E test | [e2e-unicode-normalization-test.sh](../../scripts/e2e-unicode-normalization-test.sh#L74) | [e2e-hostile-filenames-test.sh](../../scripts/e2e-hostile-filenames-test.sh#L80-L92) | Transient macOS exFAT image-creation errors fail the Unicode E2E suite. |
| 10 | UI duration, byte unit, and preset drift | [LauncherImportPresentationCore.swift](../../Sources/fyluroLauncher/LauncherImportPresentationCore.swift#L198-L210), [LauncherViewModel.swift](../../Sources/fyluroLauncher/LauncherViewModel.swift#L192-L199), [LauncherPathTemplatesStore.swift](../../Sources/fyluroLauncher/LauncherPathTemplatesStore.swift#L95-L115) | [LauncherThroughputTracker.swift](../../Sources/fyluroLauncher/LauncherThroughputTracker.swift#L365-L378), [FolderTemplate.swift](../../Sources/FyluroCore/FolderTemplate.swift#L447-L466) | Displays `"65m 00s"` instead of `"1h 05m"`, omits `.useBytes`, and adds `"Camera First (Day)"` only in app presets. |

---

## 2. Cross-Target Duplication (`FyluroCore`, `FyluroEngine`, `fyluro`, `fyluroLauncher`)

### 2.1 Volume Inspector and Receipt-Based Destination Discovery — High
- **Locations:**
  - [VolumeResolver.swift](../../Sources/fyluro/VolumeResolver.swift#L8-L108) (`MountedVolume`, `VolumeInspecting`, `VolumeInspector`)
  - [LauncherVolumeDefaults.swift](../../Sources/fyluroLauncher/LauncherVolumeDefaults.swift#L4-L148) (`LauncherMountedVolume`, `LauncherVolumeInspecting`, `LauncherVolumeInspector`)
  - [VolumeResolver.swift](../../Sources/fyluro/VolumeResolver.swift#L165-L199) (`ReceiptBasedDestinationMemory.loadLastDestinationPath`)
  - [LauncherVolumeDefaults.swift](../../Sources/fyluroLauncher/LauncherVolumeDefaults.swift#L243-L286) (`LauncherReceiptBasedDestinationDefault.suggestedDestinationPath`)
- **Duplication & Drift:** Both targets duplicate the volume struct, `heuristicScore`, `/Volumes` enumeration, `DCIM` check, sorting, and latest `_ingest_receipts` mtime lookup. Only the app filters mounted `.dmg` disk images via DiskArbitration.
- **Consolidation:** Move `MountedVolumeInspector` (with DiskArbitration filtering) and `ReceiptBasedDestinationLocator` into `FyluroEngine`. Keep the `APP_SANDBOX_CONTAINER_ID` guard in the launcher wrapper.

### 2.2 Path-Scheme Preflight Formatting and Evaluation — High
- **Locations:**
  - [IngestSession.swift](../../Sources/FyluroEngine/IngestSession.swift#L92-L128) (`IngestPreflightError.errorDescription`)
  - [CLIIngestOrchestrator.swift](../../Sources/fyluro/CLIIngestOrchestrator.swift#L109-L145) (`warnIfPathSchemePreflightNoticed`)
  - [LauncherViewModelPresentation.swift](../../Sources/fyluroLauncher/LauncherViewModelPresentation.swift#L44-L103) (`destinationPathSchemeBanner`)
  - [LauncherViewModelActions.swift](../../Sources/fyluroLauncher/LauncherViewModelActions.swift#L481-L528) (`scheduleDestinationPathSchemeCheckIfNeeded`)
  - [ArchivePathSchemeEvidence.swift](../../Sources/FyluroCore/ArchivePathSchemeEvidence.swift#L208-L259) (`ArchivePathSchemeEvaluator.evaluate`)
- **Duplication & Drift:** Real-run errors and dry-run warnings duplicate ~30 lines of message formatting, CLI flag hints, and file-list truncation (`prefix(5)` in engine/CLI vs `prefix(3)` in app). `LauncherViewModelActions` bypasses `ArchivePathSchemeEvaluator` and calls `ImportPathScheme.schemesMatch` (which trims whitespace), while `ArchivePathSchemeEvaluator` uses untrimmed raw equality.
- **Consolidation:** Put a shared `PathSchemePreflightMessageFormatter` in `FyluroEngine`. Make `ArchivePathSchemeEvaluator.evaluate` delegate equality to `ImportPathScheme.schemesMatch`, then call it from `LauncherViewModelActions`.

### 2.3 Receipt and CLI JSON Payload Serialization — High
- **Locations:**
  - `library_file_hash_changed` (8-key dict + 200-item cap): [IngestPipelinePhases.swift](../../Sources/FyluroEngine/IngestPipelinePhases.swift#L327-L338), [IngestSummaryBuilder.swift](../../Sources/FyluroEngine/IngestSummaryBuilder.swift#L154-L166), [FinalSummaryRenderer.swift](../../Sources/fyluro/FinalSummaryRenderer.swift#L157-L169)
  - `FilmModeOverride` (11-key dict): [IngestPipelinePhases.swift](../../Sources/FyluroEngine/IngestPipelinePhases.swift#L59-L91), [IngestSummaryBuilder.swift](../../Sources/FyluroEngine/IngestSummaryBuilder.swift#L186-L222)
- **Duplication & Drift:** These serialize locked receipt/JSON contract fields in multiple places. Any field change can silently drift between NDJSON receipts and CLI JSON output.
- **Consolidation:** Add `receiptPayload` helpers on `LibraryFileHashChangedWarning` and `FilmModeOverride` in `FyluroCore`, matching `PathSchemePreflightNotice.receiptPayload`.

### 2.4 Path Normalization, Case-Insensitive Folding, and Relative-Path Stripping — High
- **Locations:**
  - `normalizePath` / `pathLookupKey`: [DestinationPathPlanner.swift](../../Sources/FyluroCore/DestinationPathPlanner.swift#L411-L419), [PreCopyDuplicateChecker.swift](../../Sources/FyluroEngine/PreCopyDuplicateChecker.swift#L187-L194), [MediaTypeDirectoryResolver.swift](../../Sources/FyluroCore/MediaTypeDirectoryResolver.swift#L168-L170), [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L785-L787)
  - Relative-path stripping: [LibraryReceiptHashEvidence.swift](../../Sources/FyluroCore/LibraryReceiptHashEvidence.swift#L98-L133), [PDFReceiptReportBuilder.swift](../../Sources/FyluroCore/PDFReceiptReportBuilder.swift#L366-L369), [LauncherPathPreviewTreeBuilder.swift](../../Sources/fyluroLauncher/LauncherPathPreviewTreeBuilder.swift#L34-L40), [LauncherPathPreviewTreeBuilder.swift](../../Sources/fyluroLauncher/LauncherPathPreviewTreeBuilder.swift#L53-L59), [LauncherPlannedFolderTreeBuilder.swift](../../Sources/fyluroLauncher/LauncherPlannedFolderTreeBuilder.swift#L122-L151), [LauncherDestinationPathSchemeCache.swift](../../Sources/fyluroLauncher/LauncherDestinationPathSchemeCache.swift#L57-L66), [LauncherSupportTypes.swift](../../Sources/fyluroLauncher/LauncherSupportTypes.swift#L294-L309), [LauncherViewModelPresentation.swift](../../Sources/fyluroLauncher/LauncherViewModelPresentation.swift#L924-L931)
- **Duplication & Drift:** `DestinationPathPlanner.pathLookupKey` and `PreCopyDuplicateChecker.pathLookupKey` must match exactly or real ingests abort during planning. `PDFReceiptReportBuilder.libraryRelative` uses naive `hasPrefix` and fails on `/private` prefix mismatches (KI-16) and APFS case differences.
- **Consolidation:** Create a pure `LibraryPathNormalizer` in `FyluroCore` providing `standardizedPath`, `caseInsensitiveLookupKey`, `strippingPrivatePrefix`, and `relativePath(of:under:)`.

### 2.5 Capture Date Extraction and Date Range Computation — Medium
- **Locations:** [DestinationPathPlanner.swift](../../Sources/FyluroCore/DestinationPathPlanner.swift#L313-L322), [IngestSummaryBuilder.swift](../../Sources/FyluroEngine/IngestSummaryBuilder.swift#L217-L246), [LauncherSourceScanning.swift](../../Sources/fyluroLauncher/LauncherSourceScanning.swift#L182-L212)
- **Duplication & Drift:** Switching over `MediaCandidate.mediaType` to get `captureDateTime` repeats 4 times. `IngestSummaryBuilder` falls back to `mtime` for undated files, while `LauncherSourceScopeSummary.dateRange(from:)` drops undated files. Setup preview dates and receipt date ranges can disagree.
- **Consolidation:** Add `public var captureDateTime: Date?` on `MediaCandidate` in `FyluroCore`. Decide explicitly whether Setup preview and Receipt date ranges should both drop or include `mtime`.

### 2.6 Built-In Path Presets and `LauncherPathSchemeConfiguration` Wrapper — Medium
- **Locations:**
  - [FolderTemplate.swift](../../Sources/FyluroCore/FolderTemplate.swift#L447-L466) (`FolderTemplate.builtInPresets`) vs [LauncherPathTemplatesStore.swift](../../Sources/fyluroLauncher/LauncherPathTemplatesStore.swift#L71-L139) (`BuiltInPathPreset.all`)
  - [LauncherPathSchemeMemory.swift](../../Sources/fyluroLauncher/LauncherPathSchemeMemory.swift#L4-L40) (`LauncherPathSchemeConfiguration`) vs [ImportPathScheme.swift](../../Sources/FyluroCore/ImportPathScheme.swift#L47-L143) (`ImportPathScheme`)
- **Duplication & Drift:** `BuiltInPathPreset.all` re-parses day presets from strings and adds `"Camera First (Day)"`, which is missing from `FolderTemplate.builtInPresets`. `LauncherPathSchemeConfiguration.chronologicalLayout` silently falls back to `.yearYearMonthCompact` for custom templates instead of returning `nil`.
- **Consolidation:** Define canonical built-in presets once on `FolderTemplate` and replace `LauncherPathSchemeConfiguration` with `ImportPathScheme`.

### 2.7 `ByteCountFormatter` and Hardcoded Reserved Directory Names — Medium / Low
- **Locations:**
  - `ByteCountFormatter`: [LauncherViewModel.swift](../../Sources/fyluroLauncher/LauncherViewModel.swift#L192-L199) (omits `.useBytes`), [LauncherThroughputTracker.swift](../../Sources/fyluroLauncher/LauncherThroughputTracker.swift#L50-L57), [PDFReceiptReportBuilder.swift](../../Sources/FyluroCore/PDFReceiptReportBuilder.swift#L223-L225), [FinalSummaryRenderer.swift](../../Sources/fyluro/FinalSummaryRenderer.swift#L82), [DestinationSpaceChecker.swift](../../Sources/FyluroEngine/DestinationSpaceChecker.swift#L58-L59)
  - Hardcoded `"_ingest_receipts"` / `"_ingest_staging"` literals appear across 8 files (`ArchivePathSchemeInspector`, `ArchiveReceiptHashLookup`, `ReceiptWriter`, `IngestSession`, `StagingSessionCleanup`, `IngestRequest`, `DestinationPathPlanner`, `FolderTemplate`).
- **Consolidation:** Add one shared byte formatter helper (including `.useBytes`, `countStyle = .file`) and centralize reserved directory constants in `FyluroCore`.

### 2.8 Ancestor Path Walk and Case-Sensitive Volume Check — Medium
- **Locations:** [DestinationMediumDetector.swift](../../Sources/FyluroEngine/DestinationMediumDetector.swift#L284-L294), [DestinationIngestLock.swift](../../Sources/FyluroEngine/DestinationIngestLock.swift#L220-L229), [DirectoryPathOverlapValidator.swift](../../Sources/FyluroCore/DirectoryPathOverlapValidator.swift#L83-L114), [SafeDestinationFileOpener.swift](../../Sources/FyluroEngine/SafeDestinationFileOpener.swift#L577-L608)
- **Duplication & Architecture Note:** Four locations walk parent directories to find the deepest existing ancestor; two query `.volumeSupportsCaseSensitiveNamesKey`. `DirectoryPathOverlapValidator` performs filesystem I/O inside `FyluroCore` (ADR-009).
- **Consolidation:** Keep pure path-overlap math in `FyluroCore` and share ancestor/case-sensitivity filesystem lookup in `FyluroEngine`.

---

## 3. `FyluroCore` Duplication

### 3.1 Date, ISO-8601, and AVFoundation Creation-Date Parsers — High
- **Locations:**
  - [ImageIOPhotoMetadataExtractor.swift](../../Sources/FyluroCore/ImageIOPhotoMetadataExtractor.swift#L295-L406) (`ExifDateParser`) vs [VideoCreationDateParser.swift](../../Sources/FyluroCore/VideoCreationDateParser.swift#L3-L65)
  - ISO-8601 parsing (4 copies): [VideoCreationDateParser.swift](../../Sources/FyluroCore/VideoCreationDateParser.swift#L12-L16), [ArchivePathSchemeEvidence.swift](../../Sources/FyluroCore/ArchivePathSchemeEvidence.swift#L184-L194), [LibraryReceiptHashEvidence.swift](../../Sources/FyluroCore/LibraryReceiptHashEvidence.swift#L346-L356), [PDFReceiptReportBuilder.swift](../../Sources/FyluroCore/PDFReceiptReportBuilder.swift#L211-L218)
  - Verbatim `isCreationDateItem`: [AVFoundationVideoMetadataExtractor.swift](../../Sources/FyluroCore/AVFoundationVideoMetadataExtractor.swift#L292-L310), [AVFoundationAudioMetadataExtractor.swift](../../Sources/FyluroCore/AVFoundationAudioMetadataExtractor.swift#L74-L89)
- **Duplication & Drift:** `VideoCreationDateParser` fails on DST spring-forward gaps, omits `"yyyy:MM:dd HH:mm:ss XXX"`, and freezes `timeZone: .current` in non-`Sendable` `static let` formatters. `PDFReceiptReportBuilder` omits `.withFractionalSeconds`. `AVFoundationAudioMetadataExtractor` falls back to `moov/mvhd` creation time while `AVFoundationVideoMetadataExtractor` does not.
- **Consolidation:** Create pure, `Sendable` `CaptureDateParser` and `ISO8601TimestampParser` types in `FyluroCore` using component/ASCII parsing with injectable `TimeZone`. Share `AVMetadataCreationDateReader` for AVFoundation items.

### 3.2 Binary Endian Readers, Slice Rebasing, String Decoders, and Box Walking — High
- **Locations:**
  - Endian readers & `rebased(_:)`: [ExifIFDFieldReader.swift](../../Sources/FyluroCore/ExifIFDFieldReader.swift#L275-L303), [MinoltaMRWIdentityReader.swift](../../Sources/FyluroCore/MinoltaMRWIdentityReader.swift#L98-L114), [FujiFilmRAFIdentityReader.swift](../../Sources/FyluroCore/FujiFilmRAFIdentityReader.swift#L57-L67), [ISOBMFFBoxWalker.swift](../../Sources/FyluroCore/ISOBMFFBoxWalker.swift#L160), [ISOBMFFBoxWalker.swift](../../Sources/FyluroCore/ISOBMFFBoxWalker.swift#L190-L200), [ISOBMFFMovieHeaderCreationTimeReader.swift](../../Sources/FyluroCore/ISOBMFFMovieHeaderCreationTimeReader.swift#L83-L92), [SamsungSmtaMetadataDecoder.swift](../../Sources/FyluroCore/SamsungSmtaMetadataDecoder.swift#L50-L54), plus inline bit-shifts/rebasing in `NikonNCDTMetadataDecoder`, `GoProGPMFMetadataDecoder`, `UdtaDirectTagDecoders`, `H264SEIMDPMParser`, `DJIXtraMetadataDecoder`, `GarminUdtaUuidDecoder`, and `M2TSCameraMetadataExtractor`.
  - Verbatim 16-line `printableRun`: [PanasonicPANAMetadataDecoder.swift](../../Sources/FyluroCore/PanasonicPANAMetadataDecoder.swift#L39-L54), [VendorSignatureTagsDecoder.swift](../../Sources/FyluroCore/VendorSignatureTagsDecoder.swift#L55-L70)
  - NUL/UTF-8 string decoding: `GoProGPMFMetadataDecoder`, `NikonNCDTMetadataDecoder`, `ExifIFDFieldReader`, `H264SEIMDPMParser`, `UdtaDirectTagDecoders`, [GarminUdtaUuidDecoder.swift](../../Sources/FyluroCore/GarminUdtaUuidDecoder.swift#L31-L33), [SamsungSmtaMetadataDecoder.swift](../../Sources/FyluroCore/SamsungSmtaMetadataDecoder.swift#L35-L36)
  - Box walking: [SamsungSmtaMetadataDecoder.swift](../../Sources/FyluroCore/SamsungSmtaMetadataDecoder.swift#L16-L48) vs [ISOBMFFBoxWalker.swift](../../Sources/FyluroCore/ISOBMFFBoxWalker.swift#L158-L178) (`childBoxes(in:)`)
- **Duplication & Drift:** Helpers disagree on `startIndex` rebasing, bounds checking, and heap allocation (`subdata`). `GarminUdtaUuidDecoder` and `SamsungSmtaMetadataDecoder` do not truncate at NUL bytes. `SamsungSmtaMetadataDecoder` decodes FourCC as UTF-8 instead of Latin-1 and rejects `declaredSize == 0`.
- **Consolidation:** Add a pure, zero-copy `Sendable` `BinaryReader` and `BinaryStringDecoder` in `FyluroCore`. Route `SamsungSmtaMetadataDecoder` through `ISOBMFFBoxWalker.childBoxes(in:)`.

### 3.3 Head/Tail Search Window and Regex Helpers — High
- **Locations:** [ImageIOPhotoMetadataExtractor.swift](../../Sources/FyluroCore/ImageIOPhotoMetadataExtractor.swift#L193-L293) (`EmbeddedPhotoMetadataTextParser`) vs [EmbeddedVideoMetadataTextParser.swift](../../Sources/FyluroCore/EmbeddedVideoMetadataTextParser.swift#L119-L144), [EmbeddedVideoMetadataTextParser.swift](../../Sources/FyluroCore/EmbeddedVideoMetadataTextParser.swift#L213-L223), [EmbeddedVideoMetadataTextParser.swift](../../Sources/FyluroCore/EmbeddedVideoMetadataTextParser.swift#L346-L395)
- **Duplication & Drift:** Both duplicate `readSearchData`, `firstMatch`, `substring`, `sanitize`, and `compileRegexes`. Photo parsing omits the 128-byte UTF-8 cap and placeholder serial rejection (`"0"`, `"4294967295"`, repeated digits). Both tail reads call unbounded `readToEnd()`.
- **Consolidation:** Share pure `EmbeddedMetadataTextHelpers` (with 128-byte cap and placeholder filter) in `FyluroCore`. Consolidate bounded `read(upToCount:)` head/tail file reading in one shell helper.

### 3.4 Camera Slugging, `isOpaqueModelCode`, and Card Assessment — High / Medium
- **Locations:**
  - Camera slugging (3 copies): [CameraLabeler.swift](../../Sources/FyluroCore/CameraLabeler.swift#L177-L217), [DestinationPathPlanner.swift](../../Sources/FyluroCore/DestinationPathPlanner.swift#L374-L405), [FolderTemplate.swift](../../Sources/FyluroCore/FolderTemplate.swift#L684-L705)
  - Verbatim `isOpaqueModelCode` + `try! NSRegularExpression`: [ImageIOPhotoMetadataExtractor.swift](../../Sources/FyluroCore/ImageIOPhotoMetadataExtractor.swift#L134-L146), [ImageIOPhotoMetadataExtractor.swift](../../Sources/FyluroCore/ImageIOPhotoMetadataExtractor.swift#L181-L183), [CameraIdentityResolver.swift](../../Sources/FyluroCore/CameraIdentityResolver.swift#L256-L268), [CameraIdentityResolver.swift](../../Sources/FyluroCore/CameraIdentityResolver.swift#L281-L283)
  - `CameraCardAssessment` aggregation: [CameraLabeler.swift](../../Sources/FyluroCore/CameraLabeler.swift#L110-L145) vs [SourceScannerProgressSupport.swift](../../Sources/FyluroCore/SourceScannerProgressSupport.swift#L66-L89)
- **Duplication & Drift:** `DestinationPathPlanner.sanitizeCameraLabel` hardcodes `"unknown-camera"` and has a dead `if scalar == "-"` branch. Slugging runs twice per planned file. `isOpaqueModelCode` accounts for 2 of 4 `force_try_cast` items in `scripts/architecture-baseline.txt`.
- **Consolidation:** Expose `CameraLabeler.sanitizedFolderLabel(_:)` and `CameraLabeler.assessment(counts:rawModelByLabel:totalCandidates:)`. Replace both `isOpaqueModelCode` regexes with one pure ASCII scan and run `scripts/check-architecture.sh --update`.

### 3.5 Receipt NDJSON Header and JSON Helpers — High
- **Locations:** [ArchivePathSchemeEvidence.swift](../../Sources/FyluroCore/ArchivePathSchemeEvidence.swift#L117-L204) vs [LibraryReceiptHashEvidence.swift](../../Sources/FyluroCore/LibraryReceiptHashEvidence.swift#L135-L158), [LibraryReceiptHashEvidence.swift](../../Sources/FyluroCore/LibraryReceiptHashEvidence.swift#L332-L365)
- **Duplication & Drift:** `trimTrailingLineEndings`, `parseISO8601Timestamp`, and `strictBool` are verbatim copies. Both parse the same `SESSION_STARTED` envelope. `PDFReceiptReportBuilder.boolValue(_:)` (line 721) accepts numeric `NSNumber(value: 1)` instead of checking `CFBooleanGetTypeID()`.
- **Consolidation:** Extract an internal pure `ReceiptJSONParsing` helper in `FyluroCore` with `parseSessionStartedEnvelope(_:)`.

### 3.6 Dead Divergent `ImportPathScheme` Rendering and PDF Scheme Formatting — High
- **Locations:**
  - [ImportPathScheme.swift](../../Sources/FyluroCore/ImportPathScheme.swift#L143-L209) (`pathPrefixComponents`, `compressionDirectoryName`, `chronologicalComponents`)
  - [PDFReceiptReportBuilder.swift](../../Sources/FyluroCore/PDFReceiptReportBuilder.swift#L585-L622) (`readablePathScheme`)
- **Duplication & Drift:** `pathPrefixComponents`, `compressionDirectoryName`, and `chronologicalComponents` have zero callers in `Sources/` or `Tests/`. They silently fall back to `.yearYearMonthCompact` on custom templates, omit 4-digit year padding, and skip camera-label sanitization. `readablePathScheme` manually parses v1 scheme prefixes instead of using `FolderTemplate`.
- **Consolidation:** Delegate or remove the unused `ImportPathScheme` methods (with contract approval). Parse via `FolderTemplate.parseReceiptPathSchemeString` first in `PDFReceiptReportBuilder.readablePathScheme`.

### 3.7 Unicode Blocklist, RAW Extensions, Film Mode, Sidecars, and Minor Core Overlaps — High / Medium / Low
- **Unicode control/bidi blocklist [High]:** [TerminalTextSanitizer.swift](../../Sources/FyluroCore/TerminalTextSanitizer.swift#L27-L42) vs [FolderTemplate.swift](../../Sources/FyluroCore/FolderTemplate.swift#L772-L798). Share one `UnicodeScalarSafety` predicate in `FyluroCore`.
- **RAW extension list [Medium]:** 28 extensions copy-pasted between [ImportPathScheme.swift](../../Sources/FyluroCore/ImportPathScheme.swift#L28-L35) and [SourceScannerTraversal.swift](../../Sources/FyluroCore/SourceScannerTraversal.swift#L254-L262). Compute `photoExtensions = nonRawPhotoExtensions.union(PhotoCompressionClassifier.rawExtensions)`.
- **Film Mode eligibility & `.wav` sidecar rule [Medium]:** [FilmModeEligibility.swift](../../Sources/FyluroCore/FilmModeEligibility.swift#L9-L27) is re-implemented inline in [LibraryReceiptHashEvidence.swift](../../Sources/FyluroCore/LibraryReceiptHashEvidence.swift#L214-L220). Hardcoded `"wav"` sidecar rule appears in both [SourceScannerTraversal.swift](../../Sources/FyluroCore/SourceScannerTraversal.swift#L268) and [PDFReceiptReportBuilder.swift](../../Sources/FyluroCore/PDFReceiptReportBuilder.swift#L554-L562).
- **`VideoMetadataSnapshot` merge & fallback evidence [Medium]:** [VideoEmbeddedBoxMetadataResolver.swift](../../Sources/FyluroCore/VideoEmbeddedBoxMetadataResolver.swift#L332-L348) preserves granular decoder rules, while [VideoMetadataFallbackResolver.swift](../../Sources/FyluroCore/VideoMetadataFallbackResolver.swift#L15-L52) overwrites them. [IngestPreparationService.swift](../../Sources/FyluroCore/IngestPreparationService.swift#L49-L61) and [IngestPreparationService.swift](../../Sources/FyluroCore/IngestPreparationService.swift#L110-L122) duplicate the 12-line `"inference_fallback"` builder.
- **Canonical media directory names & sort [Low]:** [MediaTypeDirectoryResolver.swift](../../Sources/FyluroCore/MediaTypeDirectoryResolver.swift#L142-L154), [FolderTemplate.swift](../../Sources/FyluroCore/FolderTemplate.swift#L673-L682), and [DestinationPathPlanner.swift](../../Sources/FyluroCore/DestinationPathPlanner.swift#L335-L344). Deterministic path sort repeats in [SourceScanner.swift](../../Sources/FyluroCore/SourceScanner.swift#L270-L279) and [IngestPreparationService.swift](../../Sources/FyluroCore/IngestPreparationService.swift#L275-L284).

---

## 4. `FyluroEngine` Duplication

### 4.1 Six-Way Hash Comparison in `PreCopyDuplicateChecker.probe` (Active Bug) — High
- **Locations:** [PreCopyDuplicateChecker.swift](../../Sources/FyluroEngine/PreCopyDuplicateChecker.swift#L317-L326), [PreCopyDuplicateChecker.swift](../../Sources/FyluroEngine/PreCopyDuplicateChecker.swift#L381-L390), `#L466-L484`, `#L544-L563`, `#L612-L631`, **`#L689-L704` (bug)**, `#L741-L760`, `#L799-L816`
- **Duplication & Bug:** The post-hash duplicate-vs-mismatch block repeats 6 times inside `probe(targets:)`. Branch 3 (lines 689–704) omits `try recordLibraryHashChangeIfNeeded(...)`, silently dropping `LIBRARY_FILE_HASH_CHANGED` on tail-only bit-rot in collision-suffixed library files. Warning construction also duplicates between `recordLibraryHashChangeIfNeeded` and `checkHeadMismatchAgainstPriorReceipt`.
- **Consolidation:** Extract one local `handleHashComparison(...) throws -> Bool` helper inside `probe(targets:)` and route all 6 branches through it.

### 4.2 POSIX Sync, `F_NOCACHE`, `write`-All, and `strerror` Primitives — High / Medium
- **Locations:**
  - `F_FULLFSYNC`/`fsync`: [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift#L55-L82), [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift#L101-L111), [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L136-L148), [ReceiptWriter.swift](../../Sources/FyluroEngine/ReceiptWriter.swift#L412-L415), [ReceiptWriter.swift](../../Sources/FyluroEngine/ReceiptWriter.swift#L443-L458)
  - `F_NOCACHE`: [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift#L87-L99), [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L118-L129), [SafeDestinationFileOpener.swift](../../Sources/FyluroEngine/SafeDestinationFileOpener.swift#L96-L107)
  - `write`-all loop: [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift#L1032-L1080), [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L684-L706), [PDFReceiptExporter.swift](../../Sources/FyluroEngine/PDFReceiptExporter.swift#L168-L198), [ReceiptWriter.swift](../../Sources/FyluroEngine/ReceiptWriter.swift#L418-L441)
  - `lastErrnoMessage`/`strerror`: [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift#L1263-L1269), [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L781-L783), [SafeDestinationFileOpener.swift](../../Sources/FyluroEngine/SafeDestinationFileOpener.swift#L610-L612)
- **Duplication & Drift:** Only `StagingCopyEngine` retries `EINTR` on sync and preserves `.applied`/`.unsupported`/`.failed(errno:)` for `F_NOCACHE` (`ADR-005`). `ReceiptWriter.append` omits the `bytesWritten == 0` guard and reads global `errno` across statements in `flush`.
- **Consolidation:** Extract internal `POSIXFileSync`, `POSIXCacheControl`, `POSIXFileIO.writeAll`, and `POSIXErrorMessage` helpers in `FyluroEngine`.

### 4.3 Streaming SHA-256 Hashers and FD Hash Loops — High
- **Locations:** [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift#L1175-L1260) (`SHA256Hasher`), [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L753-L779), [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L815-L835) (`CommitSHA256Hasher`), [PreCopyDuplicateChecker.swift](../../Sources/FyluroEngine/PreCopyDuplicateChecker.swift#L1077-L1143), [DestinationIngestLock.swift](../../Sources/FyluroEngine/DestinationIngestLock.swift#L215-L217) (`CryptoKit`)
- **Duplication & Drift:** `SHA256Hasher` and `CommitSHA256Hasher` are verbatim copies. `StagingCommitEngine.hashFileSHA256(fd:)` lacks cancellation checks during long reads.
- **Consolidation:** Extract internal `StreamingSHA256Hasher` and `POSIXFileIO.streamSHA256(...)` in `FyluroEngine`.

### 4.4 Validated File Opens and `SafeDestinationFileOpener` Bypasses — High / Medium
- **Locations:**
  - Source open (`O_RDONLY | O_NOFOLLOW | O_NONBLOCK` + `fstat(S_IFREG)` + clear `O_NONBLOCK`): [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift#L918-L996), [PreCopyDuplicateChecker.swift](../../Sources/FyluroEngine/PreCopyDuplicateChecker.swift#L901-L936), [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L612-L627), [SafeDestinationFileOpener.swift](../../Sources/FyluroEngine/SafeDestinationFileOpener.swift#L448-L496), [SafeDestinationFileOpener.swift](../../Sources/FyluroEngine/SafeDestinationFileOpener.swift#L545-L550)
  - Exclusive create/rename/unlink & `O_NOFOLLOW` dir open: [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L563-L608), [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L629-L656), [StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift#L707-L824), [PDFReceiptExporter.swift](../../Sources/FyluroEngine/PDFReceiptExporter.swift#L77-L111), [StagingSessionCleanup.swift](../../Sources/FyluroEngine/StagingSessionCleanup.swift#L71-L86), [StagingSessionCleanup.swift](../../Sources/FyluroEngine/StagingSessionCleanup.swift#L155-L171)
- **Duplication & Safety Gap:** `StagingCommitEngine.copyAcrossVolumesNoFollow` opens `stagingPath` with raw `open(...)` instead of `fileOpener.openExistingFileForRead` and duplicates `createNewFileExclusive` / `unlinkat`. `moveStagingToFinal` does not check `isSymbolicLink` on `EEXIST` (`I-9`).
- **Consolidation:** Extract `SafeSourceFileOpener` (`I-1`). Route `StagingCommitEngine` and `StagingSessionCleanup` through `SafeDestinationFileOpener` (`I-2`, `I-9`).

### 4.5 Receipt Directory Scanning and NDJSON Line Framing — High / Medium
- **Locations:** [ArchivePathSchemeInspector.swift](../../Sources/FyluroEngine/ArchivePathSchemeInspector.swift#L170-L302), [ArchiveReceiptHashLookup.swift](../../Sources/FyluroEngine/ArchiveReceiptHashLookup.swift#L71-L247), [ReceiptBodyStreamParser.swift](../../Sources/FyluroCore/ReceiptBodyStreamParser.swift#L22)
- **Duplication & Drift:** `ArchivePathSchemeInspector` omits `SafeDestinationFileOpener` (`O_NOFOLLOW`, `S_IFREG`, `SF_DATALESS`), opens qualifying receipts twice, and lacks cancellation checks. Header/line size caps diverge: 64 KiB (`ArchivePathSchemeInspector`), 128 KiB (`ArchiveReceiptHashLookup`), and 256 KiB (`ReceiptBodyStreamParser`).
- **Consolidation:** Create internal `SafeReceiptDirectoryReader` in `FyluroEngine` backed by `SafeDestinationFileOpener`. Move bounded NDJSON line-framing with one header cap into `FyluroCore`.

### 4.6 Pipeline Helpers — Medium / Low
- **Space check headroom:** [IngestPipelinePhases.swift](../../Sources/FyluroEngine/IngestPipelinePhases.swift#L560-L575) duplicates [DestinationSpaceChecker.swift](../../Sources/FyluroEngine/DestinationSpaceChecker.swift#L48-L54) and omits the 5% headroom for `forceInsufficientDiskSpace`. Extract pure `DestinationSpaceChecker.evaluate(availableBytes:bytesToCopy:)`.
- **Collision-suffix probing:** [PreCopyDuplicateChecker.swift](../../Sources/FyluroEngine/PreCopyDuplicateChecker.swift#L424-L441), [DestinationPreviewInspector.swift](../../Sources/FyluroEngine/DestinationPreviewInspector.swift#L86-L152) (recomputes `relativePathComponents`), and [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift#L448-L503) (uses path-based `fileExists` and re-walks parent directories per suffix).
- **Stringly-typed cancellation:** Ad-hoc cancellation messages span `IngestSession.swift`, `IngestPipelinePhases.swift`, `PreCopyDuplicateChecker.swift`, `ArchiveReceiptHashLookup.swift`, and `StagingCopyEngine.swift`. Add `IngestRuntimeError.cancelled(phase:)`.
- **Minor engine cleanups:** IOKit BFS in [DestinationMediumDetector.swift](../../Sources/FyluroEngine/DestinationMediumDetector.swift#L145-L265); `runCopyPass`/`runVerifyPass`, 6x `FileFailure` construction, and unclamped `elapsedMilliseconds` in `StagingCopyEngine.swift`; `copyStartEventLock` duplicating `ThreadSafeErrorBox` in `IngestPipelinePhases.swift#L599-L617`; redundant `plannedBySourcePath` rebuild in [ScanFileListBuilder.swift](../../Sources/FyluroEngine/ScanFileListBuilder.swift#L10-L12); parallel `CopyProgressThrottle`/`PlanProgressThrottle` in [IngestSession.swift](../../Sources/FyluroEngine/IngestSession.swift#L19-L78).

---

## 5. `fyluro` and `fyluroLauncher` Duplication

### 5.1 Corrupt-File Backup and File Location Resolution — High
- **Locations:**
  - `moveUnreadableFileAside` + atomic save: [LauncherCameraCatalogMemory.swift](../../Sources/fyluroLauncher/LauncherCameraCatalogMemory.swift#L52-L88), [LauncherPathTemplatesStore.swift](../../Sources/fyluroLauncher/LauncherPathTemplatesStore.swift#L247-L284)
  - 4-tier file URL resolution: [LauncherPathTemplatesStore.swift](../../Sources/fyluroLauncher/LauncherPathTemplatesStore.swift#L4-L37), [LauncherDestinationPathSchemeCache.swift](../../Sources/fyluroLauncher/LauncherDestinationPathSchemeCache.swift#L5-L38), [LauncherCameraCatalogMemory.swift](../../Sources/fyluroLauncher/LauncherCameraCatalogMemory.swift#L4-L25), [CameraUserCatalog.swift](../../Sources/FyluroCore/CameraUserCatalog.swift#L10-L28)
- **Duplication & Drift:** Backup naming, collision loop, and atomic write are verbatim duplicates. Camera catalog omits `XCTestConfigurationFilePath` isolation (Table row #8).
- **Consolidation:** Extract `LauncherAppSupportFileLocation` (with consistent `XCTest` isolation) and `CorruptFileBackup.moveAsideIfUnreadable`.

### 5.2 Tree Builders, Duration Formatting, and Dead/Legacy Progress Plumbing — Medium
- **Tree builders:** [LauncherPathPreviewTreeBuilder.swift](../../Sources/fyluroLauncher/LauncherPathPreviewTreeBuilder.swift#L25-L76), `#L214-L273` and [LauncherPlannedFolderTreeBuilder.swift](../../Sources/fyluroLauncher/LauncherPlannedFolderTreeBuilder.swift#L117-L338) duplicate `TreeNode` insertion, sorting, and DFS flattening. Extract a generic `PathTreeBuilder`.
- **Duration formatting:** [LauncherImportPresentationCore.swift](../../Sources/fyluroLauncher/LauncherImportPresentationCore.swift#L195-L250) (`elapsedValueText` omits hours) vs [LauncherThroughputTracker.swift](../../Sources/fyluroLauncher/LauncherThroughputTracker.swift#L365-L378) (`formattedElapsed` handles hours).
- **Dead / legacy code:** `LauncherStatusTextBuilder` ([LauncherProgressStatus.swift](../../Sources/fyluroLauncher/LauncherProgressStatus.swift#L87-L187)) has zero callers in `Sources/` or `Tests/`. `ParsedReceiptUpdate` and 6 mirrored `@Published` counters ([LauncherExecutionParsing.swift](../../Sources/fyluroLauncher/LauncherExecutionParsing.swift#L79-L116), [LauncherViewModelIngest.swift](../../Sources/fyluroLauncher/LauncherViewModelIngest.swift#L92-L225), [LauncherViewModelReceiptPipeline.swift](../../Sources/fyluroLauncher/LauncherViewModelReceiptPipeline.swift#L19-L143)) contain unused branches leftover from CLI NDJSON parsing.
- **Minor launcher helpers:** 10-line scan reset block repeated 3x in [LauncherViewModelActions.swift](../../Sources/fyluroLauncher/LauncherViewModelActions.swift#L335-L377). Oxford-comma joining duplicated in [LauncherSourceScanning.swift](../../Sources/fyluroLauncher/LauncherSourceScanning.swift#L115-L133) and [LauncherFilmModeDraft.swift](../../Sources/fyluroLauncher/LauncherFilmModeDraft.swift#L104-L130).

### 5.3 Duplicated SwiftUI Views, Controls, and `#if FYLURO_DEV_HOOKS` Wiring — Medium / Low
- **`#if FYLURO_DEV_HOOKS` duplicated `init`s and call sites:** [LauncherContentView.swift](../../Sources/fyluroLauncher/LauncherContentView.swift#L14-L66), [LauncherSettingsViews.swift](../../Sources/fyluroLauncher/LauncherSettingsViews.swift#L23-L49), [FyluroLauncherApp.swift](../../Sources/fyluroLauncher/FyluroLauncherApp.swift#L61-L82), [FyluroLauncherApp.swift](../../Sources/fyluroLauncher/FyluroLauncherApp.swift#L97-L113). Pass the screenshot driver via `.environmentObject` or provide an empty release stub.
- **Shared primitives to extract into `LauncherComponents.swift`:**
  - `LauncherDisclosureToggle`: [LauncherContentView.swift](../../Sources/fyluroLauncher/LauncherContentView.swift#L344-L362), [LauncherSetupViews.swift](../../Sources/fyluroLauncher/LauncherSetupViews.swift#L376-L395)
  - `BoundedScrollContainer` (3x): [LauncherContentView.swift](../../Sources/fyluroLauncher/LauncherContentView.swift#L296-L304), [LauncherSetupViews.swift](../../Sources/fyluroLauncher/LauncherSetupViews.swift#L340-L347), [LauncherSetupViews.swift](../../Sources/fyluroLauncher/LauncherSetupViews.swift#L423-L430)
  - `LauncherTreeRowView`: [LauncherSetupViews.swift](../../Sources/fyluroLauncher/LauncherSetupViews.swift#L466-L510), [LauncherPathsSettingsView.swift](../../Sources/fyluroLauncher/LauncherPathsSettingsView.swift#L529-L555)
  - `LauncherEmptyStateView` (pre-macOS 14 fallback): [LauncherSetupViews.swift](../../Sources/fyluroLauncher/LauncherSetupViews.swift#L265-L287), [LauncherSetupViews.swift](../../Sources/fyluroLauncher/LauncherSetupViews.swift#L587-L616)
  - `FormFootnote` (font drift: `.footnote` vs `.callout`): [LauncherSettingsViews.swift](../../Sources/fyluroLauncher/LauncherSettingsViews.swift#L115-L130), [LauncherFilmModeSheet.swift](../../Sources/fyluroLauncher/LauncherFilmModeSheet.swift#L4-L18)
  - `LauncherStoreStatusBannersSection`: [LauncherPathsSettingsView.swift](../../Sources/fyluroLauncher/LauncherPathsSettingsView.swift#L33-L52), [LauncherCameraLabelsSettingsView.swift](../../Sources/fyluroLauncher/LauncherCameraLabelsSettingsView.swift#L50-L63) (also unify health state in [LauncherPathTemplatesStore.swift](../../Sources/fyluroLauncher/LauncherPathTemplatesStore.swift#L288-L291) as an enum matching `CatalogFileHealth`)
- **Low-priority UI overlaps:** Horizontal route panel ([LauncherSetupViews.swift](../../Sources/fyluroLauncher/LauncherSetupViews.swift#L45-L51), `#L88-L94` vs [LauncherRouteViews.swift](../../Sources/fyluroLauncher/LauncherRouteViews.swift#L59-L107)) and window-observer `NSViewRepresentable` ([LauncherSettingsViews.swift](../../Sources/fyluroLauncher/LauncherSettingsViews.swift#L83-L112) vs [LauncherWindowCoordinator.swift](../../Sources/fyluroLauncher/LauncherWindowCoordinator.swift#L617-L712)).

---

## 6. `scripts/` and `Tests/` Duplication

### 6.1 Python and Shell E2E Harnesses — High / Medium / Low
- **Python E2E scripts [High]:** 7–8 scripts duplicate `sha256_file`, `file_manifest`, `parse_final_json`, receipt NDJSON readers, `assert_touched_paths`, `assert_destination_only_writes`, and async polling. Three scripts define identical `file_manifest` and `path_state` functions in the same file:
  - [e2e-dry-run-truthfulness.py](../../scripts/e2e-dry-run-truthfulness.py#L22-L44)
  - [e2e-timestamp-and-write-audit.py](../../scripts/e2e-timestamp-and-write-audit.py#L28-L49)
  - [existing-hdd-e2e.py](../../scripts/existing-hdd-e2e.py#L191-L212)
  - **Consolidation:** Create `scripts/e2e_common.py` (stdlib only) and delete duplicate `path_state` copies.
- **Shell `hdiutil` and JSON/library helpers [High / Medium / Low]:**
  - `hdiutil` mount/detach: [e2e-hostile-filenames-test.sh](../../scripts/e2e-hostile-filenames-test.sh#L57-L97) (5-attempt retry) vs [e2e-unicode-normalization-test.sh](../../scripts/e2e-unicode-normalization-test.sh#L51-L82) (no retry).
  - Final JSON extraction, library file count, and tree manifest duplicate [release-common.sh](../../scripts/release-common.sh#L169-L220) across 6 shell E2E scripts.
  - 9 Python wrapper shell scripts repeat the same 12-line preamble.
  - **Consolidation:** Create `scripts/e2e-common.sh` exporting `e2e_attach_disk_image`, `e2e_detach_mounted_volumes`, JSON/manifest helpers, and `e2e_run_python_suite`.

### 6.2 macOS Bundle, Icon, and Homebrew Release Scripts — High / Medium
- **Locations:**
  - `.app` bundle, 13-flag `xcrun actool`, and `Info.plist` XML: [package-macos-app.sh](../../scripts/package-macos-app.sh#L57-L194), [run-dev-app.sh](../../scripts/run-dev-app.sh#L64-L150), [capture-screenshots.sh](../../scripts/capture-screenshots.sh#L110-L190)
  - Tap/version/SHA-256 checks: [make-cask.sh](../../scripts/make-cask.sh#L21-L69), [make-formula.sh](../../scripts/make-formula.sh#L23-L83), [release-publish.sh](../../scripts/release-publish.sh#L24-L62), [release-cut.sh](../../scripts/release-cut.sh#L26-L73), [release-prepare.sh](../../scripts/release-prepare.sh#L28-L66)
- **Duplication & Drift:** `NS*FolderUsageDescription` says `"for media imports"` in `package-macos-app.sh`, `"for media transfers"` in `run-dev-app.sh`, and is missing in `capture-screenshots.sh`. `package-macos-app.sh` does not source `release-common.sh`. `make-cask.sh` and `make-formula.sh` validate SHA-256 length only, not hex characters.
- **Consolidation:** Source `release-common.sh` in `package-macos-app.sh`. Centralize bundle/repo constants, `release_compile_app_icon`, `release_write_info_plist`, `release_require_tap_repo`, and `release_validate_sha256`.

### 6.3 Test Targets (`fyluroTests`, `FyluroEngineTests`, `fyluroLauncherTests`) — High / Medium
- **Synthetic media builders [High]:** Verbatim 105-line `writeMinimalCR2` in [FilmModeEndToEndTests.swift](../../Tests/FyluroEngineTests/FilmModeEndToEndTests.swift#L171-L274) and [ImageIOPhotoMetadataWriterTests.swift](../../Tests/fyluroTests/ImageIOPhotoMetadataWriterTests.swift#L241-L346). Six `writeTinyJPEG`/`writeTinyImage` copies span all 3 test targets.
- **Binary metadata builders [High]:** 12 files in `Tests/fyluroTests/` duplicate ISO-BMFF `box()` (7 copies; 4 use `.ascii!` and crash on `©mak`), `u16`/`u32`/TIFF builders (7 copies), and H.264 SEI builders (2 copies with different length encoding).
- **Invariant oracle & path-scheme validation [High]:** [IngestInvariantOracle.swift](../../Tests/FyluroEngineTests/IngestInvariantOracle.swift#L1154-L1215) supports v1, `audio`, and custom `FolderTemplate`. [LauncherAppE2EAssertionSupport.swift](../../Tests/fyluroLauncherTests/LauncherAppE2EAssertionSupport.swift#L148-L228) checks v1 only. [existing-hdd-e2e.py](../../scripts/existing-hdd-e2e.py#L579-L654) keeps a separate Python copy.
- **Launcher UI/accessibility test harnesses [High]:** `makeIsolatedViewModel()` diverges in isolation between `LauncherAccessibility*Tests.swift` and [LauncherHIGTestHarness.swift](../../Tests/fyluroLauncherTests/LauncherHIGTestHarness.swift#L208-L228) / [LauncherFailureAndWarningPresentationTests.swift](../../Tests/fyluroLauncherTests/LauncherFailureAndWarningPresentationTests.swift#L10-L23). Camera catalog stubs and 5 `waitUntil`/`waitUntilMain` helpers also duplicate.
- **Receipt, RNG, extractor stubs & base class [Medium / Low]:** 9 files duplicate NDJSON receipt readers/writers; 3 files duplicate SplitMix64 RNG; 3 files duplicate metadata extractor stubs; ~10 test classes reimplement temp-dir setup instead of using `RuntimeFixtureTestCase.swift`.
- **Consolidation:** Add a `FyluroTestSupport` target in `Package.swift` for media fixtures, `IngestInvariantOracle`, receipt helpers, and `SplitMix64RNG`. Add `Tests/fyluroTests/Support/BinaryFixtureBuilders.swift` and unify `LauncherCoreTestSupport.swift`.

---

## 7. Prioritized Consolidation Roadmap

Each slice is one small vertical change. Follow [AGENTS.md](../../AGENTS.md): keep `fix:` bug fixes separate from `refactor:` cleanups, and do not refactor an invariant guard inside a behavior-change commit.

1. **Slice 1 — Active bug fixes (`fix:`):**
   - Add the missing `recordLibraryHashChangeIfNeeded` call in `PreCopyDuplicateChecker.swift` branch 3 with a regression test.
   - Add the 128-byte UTF-8 cap and placeholder serial filter to `EmbeddedPhotoMetadataTextParser.sanitize`.
   - Fix `PDFReceiptReportBuilder` fractional-second ISO-8601 parsing and KI-16 `/private` relative-path stripping.
   - Add the 5-attempt `hdiutil create` retry loop to `e2e-unicode-normalization-test.sh`.
2. **Slice 2 — Engine POSIX and receipt safety (`I-5`, `I-6`, `I-9`):**
   - Extract `POSIXFileSync`, `POSIXCacheControl`, `POSIXFileIO`, `StreamingSHA256Hasher`, `SafeSourceFileOpener`, and `SafeReceiptDirectoryReader`.
   - Route `ArchivePathSchemeInspector`, `StagingCommitEngine`, and `StagingSessionCleanup` through `SafeDestinationFileOpener`.
3. **Slice 3 — Pure `FyluroCore` primitives:**
   - Extract `LibraryPathNormalizer`, `CaptureDateParser`, `ISO8601TimestampParser`, `ReceiptJSONParsing`, `BinaryReader`/`BinaryStringDecoder`, `CameraLabeler.sanitizedFolderLabel`, and `UnicodeScalarSafety`.
   - Replace both `isOpaqueModelCode` `try!` regexes with a pure ASCII scan and run `scripts/check-architecture.sh --update`.
4. **Slice 4 — Cross-target engine, CLI, and app contracts:**
   - Move `MountedVolumeInspector` and `ReceiptBasedDestinationLocator` into `FyluroEngine`.
   - Add `receiptPayload` helpers on `FilmModeOverride` and `LibraryFileHashChangedWarning`.
   - Share `PathSchemePreflightMessageFormatter` and `ArchivePathSchemeEvaluator`.
   - Remove dead `LauncherStatusTextBuilder` and decide on unused `ImportPathScheme.pathPrefixComponents`.
5. **Slice 5 — `fyluroLauncher` stores, state, and UI primitives:**
   - Unify `LauncherAppSupportFileLocation` (adding the `XCTest` guard to camera catalog) and `CorruptFileBackup`.
   - Unify `PathTreeBuilder`, elapsed-time/byte formatters, and shared SwiftUI components in `LauncherComponents.swift`.
   - Remove legacy `ParsedReceiptUpdate` indirection and duplicated `#if FYLURO_DEV_HOOKS` initializers.
6. **Slice 6 — `scripts/` consolidation:**
   - Add `scripts/e2e_common.py` and `scripts/e2e-common.sh`.
   - Source `release-common.sh` in `package-macos-app.sh` and share macOS bundle/icon/plist and Homebrew helpers.
7. **Slice 7 — `Tests/` consolidation:**
   - Add a `FyluroTestSupport` target in `Package.swift` for media fixtures, `IngestInvariantOracle`, receipt helpers, and `SplitMix64RNG`.
   - Add `Tests/fyluroTests/Support/BinaryFixtureBuilders.swift` and unify `LauncherCoreTestSupport.swift`.
