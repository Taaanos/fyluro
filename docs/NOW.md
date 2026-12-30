# Now

Product source of truth: [ROL-6-spec-and-invariants.md](ROL-6-spec-and-invariants.md).
Unbuilt ideas and deferred items: [BACKLOG.md](BACKLOG.md).

## Active

None. All recent feature and overhaul stories are merged to `main`.

## Up Next

1. **`ST-30` — Scan memory, receipt event overhead, FD cache, and AVFoundation polish** (covers `KI-21` to `KI-23` plus early return in `AVFoundationVideoMetadataExtractor.loadAVMetadata`). Cuts scan memory spikes on large cards and removes unused main-thread receipt traffic during imports.
2. **`v1.0.0` release prep** — Align sibling `fyluro-site` (`content/docs/`) user docs for `ST-20` (custom paths), `ST-24` (path-scheme guard), `ST-25` (pre-copy duplicate skip), and `ST-2` (safe volume eject). Run T2/T3 tests, verify signed `Fyluro.app` eject on real removable media, and update `VERSION` and `CHANGELOG.md`.

## Parked

- `ST-1` — Film Mode metadata strategy (`blocked`, waiting on owner Q1–Q8) → [ST-1-film-mode-metadata-strategy.md](active/ST-1-film-mode-metadata-strategy.md).
- `ST-19` — Sampled large-file verification research (`parked`) → [ST-19-incremental-speed-and-integrity-options.md](active/ST-19-incremental-speed-and-integrity-options.md).
- `ST-21` — Same-volume local folder organization via APFS `clonefile` (`parked`, overlaps `ST-27`) → [ST-21-same-volume-local-folder-organization.md](active/ST-21-same-volume-local-folder-organization.md).
- `ST-27` — Capability B: Same-volume atomic-move Organize (`parked`, proposed `ADR-013`) → [ST-27-capability-b-same-volume-organize.md](active/ST-27-capability-b-same-volume-organize.md).

## Open Bugs

- `KI-21` (`ST-30`, high): `SourceScanner.scan()` lacks an `autoreleasepool` per file (`Sources/FyluroCore/SourceScanner.swift`). Scanning 1,000 small JPEGs spikes memory to 290–424 MB RSS and risks multi-gigabyte RAM use on large cards.
- `KI-22` (`ST-30`, medium): `IngestSession` still emits `.receiptLineAppended` for every receipt line even though `LauncherViewModel` ignores it (`Sources/FyluroEngine/IngestSession.swift`, `Sources/FyluroEngine/ReceiptWriter.swift`, `Sources/fyluroLauncher/LauncherViewModelIngest.swift`). Large imports waste tens of thousands of string allocations and main-thread wakeups.
- `KI-23` (`ST-30`, low): `DirectoryFDLRUCache` leaks open descriptors when `capacity == 0` (`Sources/FyluroEngine/PreCopyDuplicateChecker.swift`). Enforce `capacity >= 1` or borrow descriptors through a closure scope.

Owner-deferred gaps (full notes in [legacy-bugs-log.md](archive/reports/legacy-bugs-log.md)):

- `KI-2`: `VERIFIED` status omits skipped unreadable files (`ROL-6` §8). Users may assume every file copied.
- `KI-3` (`S-4`): `applySourceDates` runs after `moveStagingToFinal` in `StagingCommitEngine.swift`. A date error leaves an unrecorded library file (`I-2` and `I-7` still hold).

## Workflow

- Read `docs/NOW.md` first before you start or select work.
- Log new bugs in `docs/NOW.md`. Do not add loose bug-report files in `docs/`.
- Create a spec in `docs/active/<id>-<slug>.md` only when implementation starts.
- Move finished specs to `docs/archive/stories/` and update `docs/NOW.md` in the same commit.
