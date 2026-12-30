# ST-21: Local Mac folder to library organization on the same volume

**Status:** `parked` (needs owner decisions, an ADR, and spec review before code)
**Raised:** 2026-12-02 · **Type:** Behavior and storage feature (needs an ADR and spec updates before code)
**Spec / Invariants:** `I-1`, `I-2`, `I-3`, `I-4`, `I-5`, `I-7`, `I-8`, `I-9`, `I-10`, [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md) (Sections 1, 3, 7, 8, and 11), [001-no-verification-opt-out.md](../decisions/001-no-verification-opt-out.md), [004-app-sandbox-with-ad-hoc-signing.md](../decisions/004-app-sandbox-with-ad-hoc-signing.md), [005-hardware-verification-cache-bypass.md](../decisions/005-hardware-verification-cache-bypass.md)
**Related:** `ST-19`, `ST-20`, `ST-22`, `ST-27`, [013-capability-b-same-volume-organize.md](../decisions/013-capability-b-same-volume-organize.md)

## Goal

Support organizing a local Mac folder into a Fyluro library on the same volume.
Evaluate APFS cloning (`clonefile`) against full verified copy so we make an informed decision when we start this work.

## Why this story exists

Today Fyluro treats a local Mac folder the same way it treats an external camera card.
[StagingCopyEngine.swift](../../Sources/FyluroEngine/StagingCopyEngine.swift) copies every byte to staging with `F_NOCACHE`, flushes with `F_FULLFSYNC`, and reads every byte back.
On a same-volume APFS folder-to-library run, that full copy doubles SSD writes, takes extra time, and needs full free space for the batch.

## APFS benefits for same-volume folder organization

- **Instant copy-on-write clones:** `clonefile(2)` creates an independent file entry that shares data blocks with the source in microseconds.
- **Near-zero extra disk space:** Cloned files use only metadata blocks until either file changes.
- **Lower SSD wear:** Cloning avoids writing hundreds of gigabytes of duplicate media bytes on internal NVMe drives.
- **Safe divergence for Film Mode (`I-4`):** If Film Mode rewrites EXIF on a cloned file, APFS allocates new blocks for the destination file. The source file stays unchanged (`I-1`).
- **Instant atomic commit:** Moving a staged file to its final path on the same APFS volume already uses `renameatx_np` in [StagingCommitEngine.swift](../../Sources/FyluroEngine/StagingCommitEngine.swift).

## APFS quirks and risks to handle

- **No independent physical copy:** A clone shares underlying disk blocks with the source file. If those blocks corrupt on disk, both the source and the library copy lose data.
- **Invariant tension with `I-3` and `I-5`:** Cloning skips writing new data blocks and skips write-then-read storage verification (`ADR-001`, `ADR-005`). Any clone path requires an explicit ADR and spec update.
- **Same APFS container is not the same volume:** `clonefile(2)` fails with `EXDEV` across two APFS volumes inside the same container. The engine must check `st_dev` (device ID) and fall back to verified copy when `EXDEV` occurs.
- **Preflight space checks (`DestinationSpaceChecker.swift`):** Today preflight requires free space equal to the full batch size. On a nearly full APFS drive, a strict byte-total check blocks a clone run that needs almost zero disk space.
- **Reported disk usage looks doubled:** Finder and `du` report the logical size of both the source and the clone. Users may think disk space doubled even when physical usage did not change.
- **Extended attributes copy automatically (`ST-22`):** `clonefile(2)` copies all extended attributes (`xattr`) from the source, including `com.apple.quarantine`, `com.apple.provenance`, and `com.apple.macl`. Fyluro must decide which attributes to keep or strip.
- **Timestamps and ownership (`I-8`):** `clonefile(2)` preserves timestamps by default, or resets them depending on flags and permissions. Verify `I-8` behavior explicitly in tests.
- **Self-nesting and overlap hazard (`I-9`):** Local folder organization lets a user pick a source inside the destination library, or a destination inside the source folder. The engine must reject overlapping source and destination paths to prevent recursive self-ingest.
- **App Sandbox permissions (`ADR-004`):** Both the local source folder and the destination library need valid security-scoped bookmarks before `clonefile(2)` can succeed.
- **APFS local snapshots:** Deleting the source folder later does not free disk space immediately while local Time Machine snapshots hold those blocks.

## Open questions to decide before writing code

1. **Copy vs clone vs move:** Should same-volume organization stay copy-only (`I-1`), add an opt-in APFS clone mode, or ever support move-in-place (which breaks `I-1`)?
2. **Verification rule (`I-5`):** If we allow APFS clones, should Fyluro still hash the source file once for duplicate detection (`I-2`) and receipt logging (`I-6`)?
3. **Default behavior:** Should APFS cloning require an explicit user choice (for example, an "Organize local folder" mode), or trigger automatically when source and destination share `st_dev` on APFS?
4. **Preflight space check:** How should `DestinationSpaceChecker` calculate required space when APFS cloning is active (especially if Film Mode or fallback copies run in the same batch)?
5. **Extended attributes (`ST-22`):** Which `xattr` keys should Fyluro strip after `clonefile(2)` (such as `com.apple.quarantine` and `com.apple.macl`)?
6. ~~**Overlap guard (`I-9`):** Confirm that Fyluro blocks any run where source equals destination, source contains destination, or destination contains source (after resolving symlinks).~~ **Shipped in `KI-11`** (`DirectoryPathOverlapValidator` in `IngestSession.run()`).
7. ~~**Duplicate pre-check (`ST-19`):** Should we land Option 0 in `ST-19` first so repeat local organization runs skip duplicates before staging?~~ **Shipped in `ST-25`** (`ADR-012`).
