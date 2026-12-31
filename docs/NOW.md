# Now

Product source of truth: [ROL-6-spec-and-invariants.md](ROL-6-spec-and-invariants.md).
Unbuilt ideas and deferred items: [BACKLOG.md](BACKLOG.md).

## Active

None. All recent feature and overhaul stories are merged to `main`.

## Up Next

1. **`ST-29` follow-up — One-off receipt migration script** — After the lean schema is locked, add a one-off Python migration script to convert existing `_ingest_receipts/*.ndjson` files while keeping originals as backup, preserving ingest history (`ADR-010`, `ADR-012`). Core lean NDJSON implementation is archived at [ST-29-lean-ndjson-receipt-format.md](archive/stories/ST-29-lean-ndjson-receipt-format.md).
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
