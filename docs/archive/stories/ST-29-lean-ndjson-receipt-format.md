# ST-29: Lean NDJSON Receipt Format

Status: Completed (2026-12-31)
Spec: [ROL-6-spec-and-invariants.md](../../ROL-6-spec-and-invariants.md) Sections 10 and 11

## Goal
Cut NDJSON receipt size (~90-95% smaller on large imports) before v1 locks the schema. Smaller receipts write faster, use less space on destination media, and reduce read I/O during path-scheme and hash lookups.

## Decisions
- Clean break with no dual-version v1/v2 reader support (pre-v1 only).
- Remove monolithic all-file dumps from NDJSON: `SCAN_FILE_LIST`, `PLAN_COMPUTED.files`, `SUMMARY.per_file_outcomes`, and per-file arrays in `SUMMARY.touched_paths`.
- Keep `created_directories`, `deleted_paths`, and `written_receipt_files` in `SUMMARY.touched_paths`.
- Remove ephemeral and synthetic events: `SCAN_PROGRESS`, `PLAN_PROGRESS`, `FILE_COPY_STARTED`, `FILE_COPIED`, `FILE_VERIFY_STARTED`, `FILE_VERIFIED`, per-file `FILE_COMMIT_STARTED`, `DIR_CREATED`, commit-time duplicate `FILE_COMMITTED`, and dry-run fake `executed: false` events.
- Emit one `VERIFY_COMPLETED` event (`phase: "verify"`) after Pass 2 finishes when `copied_count > 0`.
- Emit one `COMMIT_STARTED` event (`phase: "commit"`) before commit begins when files are queued to commit.
- Emit one `FILE_COMMITTED` per committed file with relative `path`, relative `final_path`, `bytes`, `hash_sha256`, `verified: true`, optional `collision_suffix`, and optional `move_strategy` (omitted for `rename`).
- Emit `CONFLICT_RENAMED` in `plan` on dry runs and in `commit` on real runs.
- Emit detailed `ERROR` on copy, verify (`hash_sha256_source`, `hash_sha256_staging`, `hash_match: false`), and commit failure (`committed_before_failure_count`, `remaining_after_failure_count`).
- Use relative paths against `SESSION_STARTED.source` and `SESSION_STARTED.destination`. Keep session-level receipt and PDF paths absolute because local temp failover writes outside `destination`.
- Drop `SUMMARY.analysis`, `resume_hook`, duplicate `status`/`outcome` pairs, and redundant `planned_final_path`.
- Pass typed `PDFReceiptFileOutcome` values in memory to `PDFReceiptExporter` and `PDFReceiptReportInput` so PDF output stays identical.
- Provide `scripts/migrate-receipts-to-lean.py` to convert legacy `_ingest_receipts/*.ndjson` receipts with automatic backups (`_pre_st29_backup`) while preserving `ADR-010` and `ADR-012` history.
