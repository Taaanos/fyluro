# ADR-013: Capability B — Same-Volume Organization by Atomic Move (Tentative)

- **Date:** 2026-12-27
- **Status:** Proposed (Tentative — not scheduled)
- **Area:** Catalog Placement / Storage / Workflow
- **Affects:** `FyluroCore`, `FyluroEngine`, `fyluro` CLI, `Fyluro.app`, `ROL-6` Sections 1, 3, 4, 7, 8, 10, 11, `ST-21`, `ST-27`

## Context

Users often keep large, unsorted media folders on local or external disks.
Organizing those folders through Ingest requires full free space for a second copy and hours of same-disk I/O.

`ROL-6` Section 1 (`Product note (2026-03-05)`) separates two capabilities:
- Capability A: verifiable copy from source to destination.
- Capability B: deterministic catalog placement.

Moving files on the same volume conflicts with four Ingest invariants:
- Moving changes the source folder (`I-1`).
- A same-volume rename skips `_ingest_staging/` (`I-3`).
- A rename does not rewrite bytes, so write-then-read transfer verification does not apply (`I-5`).
- Renaming source entries writes outside the allowed destination folders (`I-9`).

Professional media tools isolate local reorganization from card offload.
Photo Mechanic separates Ingest from Copy/Move Photos.
OffShoot (by Hedge) keeps Move as an opt-in setting for same-volume transfers.
Lightroom Classic disables Move for camera cards and enables it only for local or mounted disks.

## Proposed Decision (Tentative)

- Keep Ingest (`I-1` to `I-10`) unchanged and strictly read-only on sources.
  Do not add a move toggle to Ingest or a `--move` flag to `fyluro ingest`.
- Expose same-volume organization only as a separate workflow:
  - In `Fyluro.app`, place it behind a separate entry point (for example, `File > Organize Folder…`).
  - If exposed on the CLI, use a separate `fyluro organize` subcommand.
- Scope v1 to two non-overlapping folders on the same volume (for example, `Old_Exports/` into `PhotoLibrary/`).
  Defer true in-place library re-layout to a later phase.
- Define a dedicated Organize contract (`O-1` to `O-8`) in `ROL-6` only if the owner approves this ADR:
  - **`O-1` Same volume only.** Confirm `st_dev` matches on source and destination. Reject cross-volume runs and direct users to Ingest.
  - **`O-2` Fixed storage only.** Reject camera cards and removable volumes through DiskArbitration or IOKit.
  - **`O-3` Never overwrite (aligns with `I-2`).** Move files with atomic `renamex_np(..., RENAME_EXCL)`. Apply the `-1`, `-2` suffix chain when hashes differ.
  - **`O-4` Never delete files.** Leave confirmed duplicates (live SHA-256 per `ADR-012`) and non-media files untouched in the source folder. Do not delete empty source folders automatically in v1.
  - **`O-5` Preserve bytes and dates (aligns with `I-4`, `I-8`).** Same-inode rename keeps payload bytes and filesystem timestamps intact. Disable Film Mode in Organize.
  - **`O-6` Always write a receipt (aligns with `I-6`, `I-7`).** Write NDJSON receipts to `<DEST>/_ingest_receipts/` with `"operation": "organize"`, `old_path`, `new_path`, `st_ino`, and `size`. Keep evidence on failure.
  - **`O-7` Lock path strategy (aligns with `I-10`).** Snapshot the path scheme at run start and run path-scheme preflight (`ADR-010`).
  - **`O-8` Reversible runs.** Support receipt-backed Undo (`OrganizeRollbackSession`). Read the receipt in reverse, verify `st_ino` and size, and restore paths with `RENAME_EXCL`.
- Never label an Organize run `VERIFIED` (`ROL-6` Section 8).
  Use a distinct status label such as `ORGANIZED`.
- Hash only on target collisions by default so organizing large drives stays fast.
  Keep an optional full-batch SHA-256 audit pass open for `ADR-012` receipt hash evidence.
- Reuse existing modules where they fit:
  - `FyluroCore`: `SourceScanner`, `CameraLabeler`, `IngestPreparationService`, `DestinationPathPlanner`, `FolderTemplate`, `CollisionFilenameBuilder`.
  - `FyluroEngine`: `ArchivePathSchemeInspector`, `PreCopyDuplicateChecker`, `SafeDestinationFileOpener`, `ReceiptWriter`, `PDFReceiptExporter`.
  - New `FyluroEngine` types: `VolumeSafetyInspector`, `AtomicMoveEngine`, `OrganizeSession`, `OrganizeRollbackSession`.

## Consequences

- Removes the double-space and heavy I/O barrier for unsorted local or external drives.
- Protects storage media from unnecessary writes and seeks (`ROL-6` Section 1).
- Works on APFS, HFS+, and exFAT volumes, unlike APFS-only `clonefile(2)` evaluated in `ST-21`.
- Keeps Ingest invariants (`I-1` to `I-10`) simple and unchanged.
- Adds a second session type, receipt lifecycle, UI flow, and E2E test surface to maintain.
- Weakens the simple "Fyluro never changes the source" message if UI separation is unclear.
- Requires shipping receipt-backed Undo with v1 so users can reverse mass moves safely.

## Open Questions

1. **Relationship to `ST-21`:** Should Fyluro choose atomic move (`ADR-013`), APFS `clonefile(2)` (`ST-21`), or both as distinct options?
2. **Surface:** Should v1 be app-only, or ship both `Fyluro.app` and a `fyluro organize` CLI subcommand?
3. **Empty source folders:** Should v1 offer an explicit post-run button to remove empty folders, or leave cleanup manual?
4. **Optional audit hash:** Should v1 offer an opt-in SHA-256 audit pass to populate `ADR-012` and `ST-26` receipt hash evidence?
5. **Receipt schema integration:** How should `ArchivePathSchemeInspector` and `ArchiveReceiptHashLookup` version and parse `"operation": "organize"` receipts?
6. **In-place re-layout:** Should true in-place reorganization (source equals destination root) stay out of scope or be planned as a later phase?
