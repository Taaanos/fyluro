# ST-27: Capability B — Deterministic same-volume organization by atomic move (Organize)

**Status:** `parked` (tentative; added 2026-12-27; owner may or may not revisit)
**Raised:** 2026-12-27 · **Type:** New workflow / architecture (needs owner approval of `ADR-013` and `ROL-6` updates before code)
**Spec / Invariants:** `I-1` to `I-10` (Ingest unchanged), proposed `O-1` to `O-8`, [ROL-6-spec-and-invariants.md](../../ROL-6-spec-and-invariants.md) (Sections 1, 3, 4, 7, 8, 10, and 11), [013-capability-b-same-volume-organize.md](../../decisions/013-capability-b-same-volume-organize.md)
**Related:** `ST-21`, `ST-22`, `ST-25`, `ST-26`, `ADR-010`, `ADR-012`

## Goal

Design a separate **Organize** workflow (Capability B) that places media from one folder into a Fyluro library on the same disk using atomic moves.
Keep Ingest (`I-1` to `I-10`) strictly separate and read-only on sources.

## Why this story exists

Many users already have terabytes of unsorted media on local or external disks.
Using Ingest on the same disk requires full free space for a second copy and heavy I/O.

`ST-21` evaluates APFS-only `clonefile(2)` copies.
This story tracks atomic same-volume moves (`renamex_np(..., RENAME_EXCL)`), which work on APFS, HFS+, and exFAT with zero extra space.

## Proposed workflow and guardrails

- **v1 scope:** Move files between two non-overlapping folders on the same volume (for example, `Old_Exports/` into `PhotoLibrary/`).
  Defer true in-place library re-layout to a later phase.
- **Four-phase pipeline:**
  1. **Preflight:** Check same volume (`st_dev`), fixed storage (not removable), non-overlap, path scheme, and receipt sink.
  2. **Scan:** Find media files, sidecars, and camera metadata.
  3. **Plan:** Compute target paths and check existing target collisions with live SHA-256 (`ADR-012`).
  4. **Move & Finalize:** Create folders, log `FILE_MOVE_STARTED`, run atomic `renamex_np(..., RENAME_EXCL)`, log `FILE_MOVED`, and finalize the receipt.
- **Proposed contract (`O-1` to `O-8`):**
  - `O-1`: Same volume only (`st_dev` match).
  - `O-2`: Fixed disks only (block camera cards and removable volumes).
  - `O-3`: Never overwrite (`RENAME_EXCL` and `-1`, `-2` suffixes).
  - `O-4`: Never delete files (leave duplicates and non-media files at source; do not auto-delete empty folders in v1).
  - `O-5`: Preserve payload bytes and filesystem dates; disable Film Mode.
  - `O-6`: Write NDJSON receipts to `<DEST>/_ingest_receipts/` with `"operation": "organize"`, `old_path`, `new_path`, `st_ino`, and `size`.
  - `O-7`: Lock path strategy at run start and run path-scheme preflight (`ADR-010`).
  - `O-8`: Support receipt-backed Undo (`OrganizeRollbackSession`).
- **UI and status:**
  - Show a mandatory preview of planned moves, renamed conflicts, untouched duplicates, and untouched non-media files.
  - State clearly that the source folder changes and no files are deleted or overwritten.
  - Report status `ORGANIZED`, never `VERIFIED` (`ROL-6` Section 8).
  - Expose an **Undo Organize** action on the completion view.

## Engine and UI reuse

- **Reused from `FyluroCore`:** `SourceScanner`, `CameraLabeler`, `IngestPreparationService`, `DestinationPathPlanner`, `FolderTemplate`, `CollisionFilenameBuilder`.
- **Reused from `FyluroEngine`:** `ArchivePathSchemeInspector`, `PreCopyDuplicateChecker`, `SafeDestinationFileOpener`, `ReceiptWriter`, `PDFReceiptExporter`.
- **Reused from `fyluroLauncher`:** `LauncherPlannedFolderTreeBuilder` (for mandatory preview trees).
- **New `FyluroCore` types:** Pure organize plan types and a pure rollback planner.
- **New `FyluroEngine` types:** `VolumeSafetyInspector`, `AtomicMoveEngine`, `OrganizeSession`, `OrganizeRollbackSession`.

## Open questions to decide before writing code

See open questions Q1 to Q6 in [ADR-013](../../decisions/013-capability-b-same-volume-organize.md#open-questions).
