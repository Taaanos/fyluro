# ST-20: Custom path engine and preset templates

**Status:** `in-progress` (Slice 1 active: `ROL-6`, `FyluroCore`, `FyluroEngine`, CLI preflight)
**Raised:** 2026-11-22 · **Type:** Behavior and UI feature (`ADR-011` and `ROL-6` amendments in Slice 1)
**Spec / Invariants:** `I-1` to `I-10`, [custom-folder-schemes.md](../../specs/custom-folder-schemes.md), [011-tokenized-custom-folder-schemes.md](../../decisions/011-tokenized-custom-folder-schemes.md), [ROL-6-spec-and-invariants.md](../../ROL-6-spec-and-invariants.md) (Sections 1, 2, 3, 4, 5, 6, 7, 9, 10, 11, and 12)

## Goal

Let users build custom destination folder schemas from allowlisted path tokens in `Fyluro.app`.
Include saved templates, built-in v1 presets, a visual folder-tree preview, and `ADR-010` compatibility.

## Settled specification (2026-12-26)

Read [custom-folder-schemes.md](../../specs/custom-folder-schemes.md) for the complete grammar, validation, collapse, receipt, persistence, UX, and test specification.

Key decisions:
- **Closed 8-token allowlist:** `YYYY`, `MM`, `DD`, `YYYYMM`, `YYYYMMDD`, `camera_model`, `media_type`, `raw_split`.
- **Separators only:** Use `-` or `_` inside segments and `/` between segments. No free-form static text.
- **Mandatory date token:** Every template requires at least one capture-date token.
- **`raw_split`:** Photo-only (`RAW` / `Non-RAW`). Collapses on videos and audio without dangling separators.
- **Audio exception:** Keep `<chronological>/audio/<filename>`. Mirror the template's date segments.
- **Undated fallback:** Prepend `_unsorted` and keep remaining non-date segments after collapse.
- **Film Mode:** Render `DD` and `YYYYMMDD` with day `01` and show a non-blocking Setup notice.
- **Surface:** App-only template editor (`Settings > Paths`, `PathTemplates.json`). The CLI keeps v1 flags.
- **Receipts (`ADR-010`):** Keep exact legacy strings for all 12 v1 schemes and canonical `{token}` strings for custom templates.
- **Deferred out of scope:** `camera_serial`, `event_tag`, `card_label`, `ingest_date`, and filename renaming.

## Future idea: macOS decision model (out of scope for v1 of `ST-20`)

- Keep any future on-device macOS model outside `FyluroCore` and `FyluroEngine` so `I-10` and `I-2` stay intact.
- Use the model only to propose choices in the UI before the user starts the run.
- Rank saved presets from the scan inventory (camera mix, media ratios, and date span).
- Convert natural-language descriptions strictly into validated path tokens so `I-9` stays safe.
- Suggest friendly names for unknown model codes in `CameraCatalog.json` for user approval.
- Record only the user-approved template in the receipt (`I-6`).

## Next step

Post a Plan Handshake for `ST-20` Slice 1 (apply the verbatim `ROL-6` amendments from Section 12 of [custom-folder-schemes.md](../../specs/custom-folder-schemes.md), then implement `FyluroCore` and `FyluroEngine` support).
