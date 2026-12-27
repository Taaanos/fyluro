# ADR-012: Live-Hash Pre-Copy Duplicate Skip

- **Date:** 2026-12-27
- **Status:** Accepted
- **Area:** Verification / Planning / Storage
- **Affects:** `FyluroCore`, `FyluroEngine`, `fyluro` CLI, `Fyluro.app`, `ROL-6` Sections 3, 5, 7, 8, 9, 10, 11, 12, `ADR-001`, `ST-25`

## Context

Users keep weeks of media on one large card and ingest new files daily into the same library.
Today, Fyluro passes `existingFinalFiles: [:]` to `DestinationPathPlanner`.
As a result, Fyluro copies, flushes, verifies, and discards already-archived files.
This wastes SSD writes and requires free space for the full card.

`ADR-001` rejects ledger-based and metadata-only skipping (`I-5`).
Live SHA-256 verification against existing library files removes wasted staging writes and free-space requirements without trusting stored state.

## Decision

- Run live-hash duplicate detection during the existing `plan` phase.
  Keep the 6 fixed phases (`scan`, `plan`, `copy`, `verify`, `commit`, `finalize`) and strict `plan`-before-`copy` order (`I-3`).
- Compute each file's untruncated base final path (after `MediaTypeDirectoryResolver` casing resolution) in `FyluroCore`.
  Run probes in `FyluroEngine`, grouped by destination leaf directory with a bounded directory-FD LRU cache (16 to 32 FDs, closed when `plan` ends).
  Keep `DestinationPathPlanner` input order unchanged so collision suffixes stay deterministic.
- Extract a shared `SafeDestinationFileOpener` used by both `plan` and `StagingCommitEngine`.
  Enforce `O_NOFOLLOW`, `O_NONBLOCK`, `S_IFREG`, `KI-16` `/private` containment, and `F_NOCACHE` (ignoring `ENOTSUP`, `EINVAL`, and `ENOTTY`).
- Walk the base path and `-1`, `-2` suffix chain with `CollisionFilenameBuilder` (`KI-12` 255-byte limit, capped at `100_000`).
  Stop at the first absent slot.
  Record different-size or non-regular occupied entries with `nil` hash.
- Open matching-size source files with `O_RDONLY | O_NOFOLLOW | O_NONBLOCK`.
  Verify `S_IFREG` and `st_size == candidate.sizeBytes`.
  Abort in `plan` (CLI exit code `4`) on source or destination symlinks, size changes, or read errors (`I-1`, `I-9`).
- Check `st_flags & SF_DATALESS` on `fstatat` metadata before `openat` or `read`.
  Fail fast in `plan` on cloud-evicted destination files (such as iCloud Drive or FileProvider placeholders) instead of triggering silent downloads.
- Run a 64 KiB head-probe first, caching the source 64 KiB slice across suffix checks.
  Reject non-matching same-size files immediately.
  Never accept a duplicate from a head-probe (`I-5`).
- When byte size and first 64 KiB match, hash both files to EOF with full live SHA-256 (`I-5`).
  Require exact byte-count and digest equality.
  - Set `F_NOCACHE` on the existing library file when `hardwareVerification` is `true`.
  - Detect whether source and destination share one physical disk (`st_dev` and IOKit/BSD whole-disk parent).
  - Stream sequentially (source then library) when both sit on the same physical disk (`ROL-6` Section 1, `ADR-008`).
  - Stream with two independent, non-lockstep 2 to 4 MiB readers when they sit on separate disks.
  - Cache computed hashes within `plan` by `(st_dev, st_ino)` for library files and by source path for source files.
  - Check `shouldCancel()` per file and per read buffer.
- Separate existing-library occupancy from same-batch occupancy in `DestinationPathPlanner`.
  Never mark an uncommitted same-batch file as `duplicate_not_copied` (`I-2`).
- Record `(st_dev, st_ino, st_size, st_mtimespec)` for each plan-skipped library file.
  Re-check each skipped file with `fstatat` before `finalize`.
  Abort if a skipped library file disappeared or changed during the run.
  Assume a single-writer local or external library during ingest.
- Exclude confirmed plan-time duplicates from `DestinationSpaceChecker`.
- **Film Mode (`I-4`, Option A):** Disable duplicate matching in both `plan` and `commit` for writable Film Mode photo formats only (JPEG, TIFF, HEIC, PNG).
  Unmodified RAW photos and photo sidecars keep their original bytes and deduplicate normally.
- **Receipts and `ADR-010` (`I-6`):**
  - Stop emitting `FILE_COMMITTED` during `plan`.
  - Log `hash_sha256_source` and `duplicate_of_path` on `DUPLICATE_SKIPPED`, and `bytes_checked_existing` in `SUMMARY`.
  - Exclude skipped duplicates from `touched_paths.planned_final_files`.
  - Count `conflicts_renamed` from committed results on real runs (and plan results on dry runs), preserving `plannedCollisionSuffix` in `StagingCommitEngine`.
  - Harden `ArchivePathSchemeEvidence` so crash commit evidence requires `phase == "commit"` and `executed == true`, and `duplicate_not_copied`-only evidence requires `status == "completed"`.
- **Progress, dry run, and app Setup:**
  - Emit `PLAN_PROGRESS` / `planProgress` events with periodic receipt flushes (`ADR-003`) in Slice 2.
  - Run live-hash checks during `--dry-run` and write CLI progress to `stderr` (keeping `--json` on `stdout` clean).
  - Add a non-blocking `stat()` space estimate on `Fyluro.app` Setup.
  - Remove duplicate unsafe `FileHandle` hashing from `LauncherPlannedFolderTreeBuilder.swift`.
  - Never pass Setup preview hashes into `IngestSession` (`I-5`, `I-10`).

## Consequences

- Cuts staging writes and required free space by up to 93% and destination I/O by up to 64% on incremental offloads with zero loss of `I-5` guarantees.
- Strengthens commit-time duplicate hashing by adding `F_NOCACHE` via `SafeDestinationFileOpener`.
- Updates `ADR-001` consequences: repeat runs no longer re-copy confirmed duplicates, while still forbidding stored-state or metadata-only skips.
- Wall-clock speed on card-bound setups (slow SD reader to fast SSD) still depends on reading source bytes.
  Live progress prevents silent waits.
- Under `I-3` (`plan`-before-`copy`), a source `EIO` on an old card file aborts in `plan` before copying new files.
  A future story can revisit rescue-first copy waves if needed.
- On same-size mismatches, the engine emits receipt-gated `LIBRARY_FILE_HASH_CHANGED` warnings only when `H_receipt != H_disk`, without using receipts to skip verification (`I-5`).
