# ADR-010: Path-Scheme Mismatch Preflight Guard and Local Per-Folder Cache

- **Date:** 2026-12-26
- **Status:** Accepted
- **Area:** Preflight / Receipts / Storage
- **Affects:** `FyluroCore`, `FyluroEngine`, `fyluro` CLI, `Fyluro.app`, `ROL-6` Sections 9, 10, 11, 12, `ST-24`

## Context

Duplicate detection in Fyluro is path-scoped (`I-2`, `ROL-6` Section 7).
If a user ingests the same card into an existing archive with a different path scheme, every file resolves to a new path.
Fyluro does not detect the duplicates and creates a split folder structure.
A single Mac often runs Fyluro with global scheme settings across multiple archives with different layouts.

## Decision

- Use existing NDJSON receipts in `<DEST>/_ingest_receipts/` as the source of truth. Keep `path_scheme` unchanged to preserve the receipt contract.
- Count only non-dry-run receipts that prove library impact (`committed > 0`, `duplicate_not_copied > 0`, or crashed with `FILE_COMMIT_STARTED` or `FILE_COMMITTED`).
- Compare the chosen scheme string against the latest qualifying receipt only (sorting by `SESSION_STARTED` timestamp descending, breaking ties by file modification time then filename).
- Never treat unreadable `.ndjson` receipts as empty. Ignore hidden entries such as `._*` AppleDouble files.
- Enforce the check in `IngestSession.run()` after overlap preflight and before creating a receipt or staging folder (`I-9`).
- Block mismatched real runs and unreadable `.ndjson` receipts unless explicitly overridden for that run (`allowPathSchemeChange`).
- Allow dry runs on mismatch with a warning and additive receipt fields (`path_scheme_mismatch`, `archive_path_scheme`, or unreadable receipt fields).
- Record additive override fields (`path_scheme_override`, `previous_path_scheme`, or unreadable receipt fields) in `SESSION_STARTED` and `SUMMARY` on overridden real runs.
- Keep destination drives free of mutable scheme marker files (`I-9`). The app uses a local plist cache in Application Support validated against `_ingest_receipts/` metadata to reduce HDD head seeks (`ROL-6` Section 1).
- Defer automatic scheme switching to a future opt-in story.

## Consequences

- Existing archives get immediate protection with no migration step.
- The evidence travels with the destination drive across Macs, the app, and the CLI.
- Deleting the app's local plist cache causes no harm because receipts rebuild it.
- Comparing by canonical `path_scheme` string stays compatible with future tokenized paths (`ST-20`).
