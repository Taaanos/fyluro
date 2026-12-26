# ADR-011: Tokenized Custom Folder Schemes

- **Date:** 2026-12-26
- **Status:** Accepted
- **Area:** Path Planning / App / Receipts
- **Affects:** `FyluroCore`, `FyluroEngine`, `fyluro` CLI, `Fyluro.app`, `ROL-6` Sections 4, 5, 10, 11, 12, `ST-20`

## Context

The v1 fixed 12-scheme matrix is too rigid for day-based and camera-first workflows.
Free-form text templates risk `I-2` and `I-9` regressions, such as `DateFormatter` typo corruption or cross-filesystem illegal characters.

## Decision

- Use a closed allowlist of 8 tokens (`YYYY`, `MM`, `DD`, `YYYYMM`, `YYYYMMDD`, `camera_model`, `media_type`, `raw_split`) and separators `-` or `_`.
- Allow no free-form static text segments and never fall back to `DateFormatter`.
- Require at least one capture-date token in every template.
- Keep `raw_split` photo-only (`RAW` / `Non-RAW`); collapse it on videos and audio without dangling separators.
- Route undated files to `<DEST>/_unsorted/<non-date segments>/<filename>`.
- Keep the standalone audio exception (`<chronological>/audio/<filename>`) and mirror the template's date segments.
- Render Film Mode day tokens (`DD`, `YYYYMMDD`) with day `01` and show a non-blocking inline notice on Setup.
- Keep exact legacy `path_scheme` strings for all 12 v1 schemes and use canonical `{token}` strings for custom templates.
- Compare parsed `FolderTemplate` values structurally in `ADR-010` preflight; keep raw string fallback for unknown future formats.
- Keep custom template authoring app-only (`PathTemplates.json` in Application Support); keep CLI on v1 flags.
- Defer `camera_serial`, `event_tag`, `card_label`, and `ingest_date` to protect `I-2` duplicate detection and `ROL-6` Section 6.

## Consequences

- Existing v1 libraries and receipts stay byte-compatible with zero migration.
- Cross-Mac recovery works from receipts alone without writing template files to destination drives (`I-9`).
- A single `FolderTemplate` model backs built-in presets, custom templates, live previews, and real planning.
- The CLI cannot create custom-template layouts directly, and blocks real runs against custom-template archives unless overridden (`ADR-010`).
- Future ADRs can extend the closed token allowlist (for example, `event_tag` or `camera_serial`) without replacing the grammar.
