# Now

Product source of truth: [ROL-6-spec-and-invariants.md](ROL-6-spec-and-invariants.md).
Unbuilt ideas and deferred items: [BACKLOG.md](BACKLOG.md).

## Active

None. All recent feature and overhaul stories are merged to `main`.

## Up Next

1. **`ST-29` — Lean NDJSON receipt format (pre-v1 cleanup)** — Cut receipt bloat (~90–95% smaller on large runs) before v1 locks the schema. Owner-approved decisions:
   - Make a clean break with no dual-version v1/v2 reader support (pre-v1 only; update `ROL-6` §10, `ReceiptBodyStreamParser`, `LibraryReceiptHashParser`, and receipt tests in the same slice).
   - Remove monolithic all-file dumps from NDJSON (`SCAN_FILE_LIST`, `PLAN_COMPUTED.files`, `SUMMARY.per_file_outcomes`, and per-file arrays in `SUMMARY.touched_paths`; keep `created_directories`, `deleted_paths`, and `written_receipt_files`).
   - Remove ephemeral and synthetic events (`SCAN_PROGRESS`, `PLAN_PROGRESS`, `FILE_COPY_STARTED`, `FILE_VERIFY_STARTED`, per-file `FILE_COMMIT_STARTED` replaced by one `COMMIT_STARTED` event, `DIR_CREATED`, commit-time duplicate `FILE_COMMITTED`, and dry-run fake `executed: false` events).
   - Emit 1 per-file success event (`FILE_COMMITTED` carrying relative `path`, relative `final_path`, `bytes`, `hash_sha256`, `verified: true`, and optional `collision_suffix` / `move_strategy`); emit detailed `ERROR` on copy, verify, or commit failure.
   - Use relative paths against `SESSION_STARTED.source` and `SESSION_STARTED.destination`; drop `SUMMARY.analysis`, `resume_hook`, duplicate `status`/`outcome` pairs, and redundant `planned_final_path`.
   - Pass `per_file_outcomes` in memory to `PDFReceiptExporter` / `PDFReceiptReportInput` so PDF output stays identical.
2. **`v1.0.0` release prep** — Align sibling `fyluro-site` (`content/docs/`) user docs for `ST-20` (custom paths), `ST-24` (path-scheme guard), `ST-25` (pre-copy duplicate skip), and `ST-2` (safe volume eject). Run T2/T3 tests, verify signed `Fyluro.app` eject on real removable media, and update `VERSION` and `CHANGELOG.md`.

## Parked

- `ST-1` — Film Mode metadata strategy (`blocked`, waiting on owner Q1–Q8) → [ST-1-film-mode-metadata-strategy.md](active/ST-1-film-mode-metadata-strategy.md).
- `ST-19` — Sampled large-file verification research (`parked`) → [ST-19-incremental-speed-and-integrity-options.md](active/ST-19-incremental-speed-and-integrity-options.md).
- `ST-21` — Same-volume local folder organization via APFS `clonefile` (`parked`, overlaps `ST-27`) → [ST-21-same-volume-local-folder-organization.md](active/ST-21-same-volume-local-folder-organization.md).
- `ST-27` — Capability B: Same-volume atomic-move Organize (`parked`, proposed `ADR-013`) → [ST-27-capability-b-same-volume-organize.md](active/ST-27-capability-b-same-volume-organize.md).

## Open Bugs

None.

Owner-deferred gaps (full notes in [legacy-bugs-log.md](archive/reports/legacy-bugs-log.md)):

- `KI-2`: `VERIFIED` status omits skipped unreadable files (`ROL-6` §8). Users may assume every file copied.
- `KI-3` (`S-4`): `applySourceDates` runs after `moveStagingToFinal` in `StagingCommitEngine.swift`. A date error leaves an unrecorded library file (`I-2` and `I-7` still hold).

## Workflow

- Read `docs/NOW.md` first before you start or select work.
- Log new bugs in `docs/NOW.md`. Do not add loose bug-report files in `docs/`.
- Create a spec in `docs/active/<id>-<slug>.md` only when implementation starts.
- Move finished specs to `docs/archive/stories/` and update `docs/NOW.md` in the same commit.
