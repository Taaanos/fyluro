# Custom Folder Schemes Specification

- **Status:** Approved (2026-12-26; `ST-20`)
- **Date:** 2026-12-26
- **Scope:** App-only custom folder template editor (`Fyluro.app`); `FyluroCore` and `FyluroEngine` path planning; CLI keeps v1 flags.
- **Related:** `ROL-6` Sections 1, 2, 3, 4, 5, 6, 7, 9, 10, 11, and 12; `I-1` to `I-10`; `ADR-002`, `ADR-007`, `ADR-009`, `ADR-010`, `ADR-011`; `ST-20`, `ST-24`.

## 1) Purpose and Scope

This specification defines how users build deterministic destination folder layouts from allowlisted tokens in `Fyluro.app`.

### In scope
- **Folder paths only.** Source filenames do not change except for collision suffixes (`ROL-6` Sections 4 and 7, `I-2`).
- **Photo and video parity.** Every token either resolves for both photos and videos or follows a deterministic collapse rule.
- **App-only authoring.** `Fyluro.app` provides the template editor and saved presets. The `fyluro` CLI keeps its existing v1 flags (`--path-chronological`, `--path-no-camera`, `--path-split-raw`).
- **Zero breaking changes to v1 libraries.** All 12 v1 schemes remain built-in presets. They produce identical output paths and identical receipt `path_scheme` strings.

### Out of scope
- **Free-form static text segments.** Static text increases `I-9` injection risk and makes scheme comparison ambiguous.
- **Filename renaming and `{Sequence}` tokens.** `ROL-6` Section 4 keeps original source filenames.
- **`camera_serial` token.** `ROL-6` Section 6 forbids camera serial tokens in folder labels.
- **`event_tag`, `card_label`, and `ingest_date` tokens.** These tokens can break path-scoped duplicate detection under `I-2` across reruns. A future ADR can revisit them.
- **Photo-only or video-only technical tags.** Tags such as lens, ISO, focal length, FPS, or resolution lack photo and video parity. They also increase scan I/O cost.

## 2) Token Catalog

Templates use a closed allowlist of **8 tokens** across **4 families**. Unknown tokens never fall back to `DateFormatter`.

| Token ID | Family | Photo output | Video output | Audio output | Fallback / Empty rule |
| --- | --- | --- | --- | --- | --- |
| `YYYY` | Date | 4-digit year (`2026`) | 4-digit year (`2026`) | Used in Audio prefix | Missing date triggers `_unsorted` (§5) |
| `MM` | Date | 2-digit month (`01`–`12`) | 2-digit month (`01`–`12`) | Used in Audio prefix | Missing date triggers `_unsorted` (§5) |
| `DD` | Date | 2-digit day (`01`–`31`) | 2-digit day (`01`–`31`) | Used in Audio prefix | Missing date triggers `_unsorted` (§5); Film Mode renders `01` (§8) |
| `YYYYMM` | Date | Compact year-month (`202605`) | Compact year-month (`202605`) | Used in Audio prefix | Missing date triggers `_unsorted` (§5) |
| `YYYYMMDD` | Date | Compact year-month-day (`20260528`) | Compact year-month-day (`20260528`) | Used in Audio prefix | Missing date triggers `_unsorted` (§5); Film Mode renders day `01` (§8) |
| `camera_model` | Identity | Normalized ASCII kebab-case label | Normalized ASCII kebab-case label | Ignored (§6) | Missing/insufficient metadata renders `unknown-camera` (`ROL-6` §6) |
| `media_type` | Media | `Photos` (or existing on-disk casing) | `Videos` (or existing on-disk casing) | Ignored (§6) | Never empty for photos or videos |
| `raw_split` | Compression | `RAW` or `Non-RAW` (`PhotoCompressionClassifier.rawExtensions`) | Empty (collapses §4) | Ignored (§6) | Collapses cleanly on video and audio |

### Design notes
- **`YYYY-MM` and `YYYY-MM-DD` are composite, not atomic.** Users express them as `{YYYY}-{MM}` and `{YYYY}-{MM}-{DD}` using the `-` separator. This keeps one canonical AST per layout for `ADR-010` comparison. The app UI may offer quick-insert chips for `YYYY-MM` and `YYYY-MM-DD` that insert `{YYYY}-{MM}` and `{YYYY}-{MM}-{DD}`.
- **Calendar and timezone.** Date tokens use the Gregorian calendar in the runner-local timezone. Capture dates follow the priority order in `ROL-6` Section 5.
- **Camera catalog interaction.** `camera_model` uses `CameraLabeler.forRun(usingUserCatalog:)` (`ROL-6` Section 6, `ADR-002`, `ADR-007`), snapshotted at run start (`I-10`). Camera inference still runs for all photos and videos when `camera_model` is omitted from the template.

## 3) Template Grammar and Validation Rules

```text
FolderTemplate  := Segment ( "/" Segment )*
Segment         := Token ( Separator Token )*
Separator       := "-" | "_"
Token           := "YYYY" | "MM" | "DD" | "YYYYMM" | "YYYYMMDD"
                 | "camera_model" | "media_type" | "raw_split"
```

A throwing initializer in `FyluroCore` enforces these validation rules:

1. **Segment count:** Allow 1 to 8 segments inclusive.
2. **Tokens per segment:** Allow 1 to 6 tokens inclusive.
3. **Mandatory capture date:** Require at least 1 date token (`YYYY`, `MM`, `DD`, `YYYYMM`, or `YYYYMMDD`).
4. **No free-form literals:** Allow only the 8 tokens and intra-segment separators (`-` or `_`).
5. **Non-date token uniqueness:** Allow each of `camera_model`, `media_type`, and `raw_split` at most once per template.
6. **Date token repetition:** Allow date tokens to repeat across segments (for example, `{YYYY}/{YYYY}-{MM}-{DD}`). Reject identical tokens inside the same segment (for example, `{YYYY}-{YYYY}`).
7. **Reject unknown tokens:** Reject unknown or misspelled token identifiers during parse and validation. Never pass tokens to `DateFormatter`.

## 4) Segment Rendering, Conditional Collapse, and Path Safety (`I-9`)

### Deterministic collapse algorithm
Each segment holds an ordered list `[t_0, (sep_1, t_1), (sep_2, t_2), ...]`.

1. Evaluate each token against the file context to `String?`.
2. Keep only tokens whose value is non-nil and non-empty.
3. If zero tokens survive, omit the entire segment.
4. Emit the first surviving token with no leading separator.
5. For each later surviving token, emit its own `precedingSeparator` followed by the token value.

Worked examples for a video file (`sony-ilce-7m4`, `2026`):
- Standalone `{raw_split}` → segment omitted.
- Combined `{media_type}_{raw_split}` → `Videos` (no trailing `_`).
- Combined `{raw_split}-{camera_model}` → `sony-ilce-7m4` (no leading `-`).
- Combined `{YYYY}_{raw_split}-{camera_model}` → `2026-sony-ilce-7m4`.

### Media type folder casing
- When a segment contains only `{media_type}`, `MediaTypeDirectoryResolver` preserves existing on-disk `Photos`/`photos` or `Videos`/`videos` casing in that parent directory.
- When `{media_type}` combines with another token in one segment (for example, `{media_type}_{raw_split}`), render canonical `Photos` or `Videos` without probing for standalone casing.

### Defense-in-depth `I-9` sanitization and filesystem limits
The closed token set already prevents path separators, leading dots, leading underscores, and reserved operational names. The engine still applies a post-render guard to every component:

1. Strip or reject `/ \ : ? * < > | "`, control and bidi characters, leading dots, and trailing dots or spaces (APFS, HFS+, exFAT, and SMB safety).
2. Truncate any component longer than 255 UTF-8 bytes on a Unicode `Character` boundary.
3. Reject any rendered top-level component equal to `_ingest_staging`, `_ingest_receipts`, `.`, or `..` (and reserve `_unsorted` for Fyluro's Section 5 undated routing).
4. Reject an empty final directory list. A file must never land directly at `<DEST>/<filename>`.

Staging paths mirror the exact resolved relative directory under `<DEST>/_ingest_staging/<SessionID>/...` (`I-3`).

## 5) Undated Files (`_unsorted`) Rule

When a file has no valid capture date:
1. Prepend `_unsorted` as the top-level directory component.
2. Evaluate all template segments in order. Treat every date token (`YYYY`, `MM`, `DD`, `YYYYMM`, `YYYYMMDD`) as `nil`.
3. Apply the Section 4 collapse rule.

Worked examples:
- `{YYYY}/{YYYYMM}/{camera_model}/{media_type}/{raw_split}` → `_unsorted/sony-ilce-7m4/Photos/RAW/<filename>` (matches v1).
- `{camera_model}/{YYYY}/{MM}/{media_type}` → `_unsorted/sony-ilce-7m4/Photos/<filename>`.
- `{YYYY}-{MM}-{DD}_{camera_model}/{media_type}` → `_unsorted/sony-ilce-7m4/Photos/<filename>`.
- `{YYYY}/{YYYY}-{MM}-{DD}` → `_unsorted/<filename>`.
- Undated standalone audio → `_unsorted/audio/<filename>` (matches v1).

## 6) Standalone Audio Exception (`ROL-6` Sections 4 and 6)

Standalone audio keeps the v1 flat-bucket exception: `<DEST>/<chronological>/audio/<filename>`. It ignores `camera_model`, `media_type`, and `raw_split`.

Derive `<chronological>` from the active template as follows:
1. If the audio file has no capture date, route to `<DEST>/_unsorted/audio/<filename>`.
2. Otherwise, evaluate all template segments in order. Treat all non-date tokens (`camera_model`, `media_type`, `raw_split`) as `nil`.
3. Apply the Section 4 collapse rule.
4. Append `audio`.

Because Section 3 requires at least one date token, the derived chronological prefix is always non-empty.

Worked examples:
- `{YYYY}/{YYYYMM}/{camera_model}/{media_type}` → `2026/202605/audio/REC001.WAV` (identical to v1).
- `{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}` → `2026/2026-05-28/audio/REC001.WAV`.
- `{YYYY}-{MM}_{camera_model}/{media_type}` → `2026-05/audio/REC001.WAV`.

WAV dual-role rule (`ROL-6` Section 5): A `.WAV` file paired by same directory and basename with a video file is a video sidecar. It follows Section 7, not the standalone audio rule.

## 7) Sidecars and Collisions (`ROL-6` Sections 5 and 7, `I-2`)

- **Sidecars inherit the primary directory.** Every matched sidecar commits into the exact resolved final directory of its associated primary media file. Sidecars never evaluate tokens independently.
- **Shared sidecars.** When a RAW file and a JPEG share one sidecar, the engine deduplicates by `absolutePath`. It pairs the sidecar with its first matching candidate in scan order.
- **Collisions and duplicates (`I-2`).** Behavior is unchanged from `ROL-6` Section 7. Duplicate detection remains path-scoped. Collisions receive `-1`, `-2`, ... suffixes with Unicode boundary trimming to stay within 255 UTF-8 bytes.

## 8) Film Mode Interaction (`ROL-6` Section 5)

Film Mode collects `year`, `month`, and `camera`. It sets `FilmModeOverride.captureDate` day to `1` (`YYYY-MM-01`).

When Film Mode is active and the chosen template contains `DD` or `YYYYMMDD`:
- The engine renders day as `01` (for example, `DD` → `01`, `YYYYMMDD` → `20260501`).
- `Fyluro.app` shows a non-blocking inline notice on the Setup screen. The notice states that Film Mode uses month-only dates and renders day tokens as `01`.

Film Mode photos evaluate `camera_model` (from the Film Mode camera field), `media_type` (`Photos`), and `raw_split` (RAW scans → `RAW`; JPEG, TIFF, HEIC, and PNG scans → `Non-RAW`).

## 9) Canonical Receipt Representation and `ADR-010` Compatibility (`I-6`, `I-10`)

### Legacy v1 strings
When a `FolderTemplate` matches one of the 12 v1 schemes (`YYYY/YYYYMM | YYYY/MM | YYYY` × optional `camera_model` × `media_type` × optional `raw_split`), `path_scheme` emits the exact legacy v1 string.

Example:
```text
YYYY/YYYYMM/<Camera>/<Photos|Videos>/<filename> ; _unsorted/<Camera>/<Photos|Videos>/<filename>
```

### Canonical format for custom templates
Custom (non-v1) templates use this canonical string in `SESSION_STARTED.path_scheme` and `SUMMARY.path_scheme`:

```text
<dated_template>/<filename> ; <unsorted_template>/<filename>
```

- Render tokens as `{YYYY}`, `{MM}`, `{DD}`, `{YYYYMM}`, `{YYYYMMDD}`, `{camera_model}`, `{media_type}`, and `{raw_split}`.
- Write `-` and `_` literally between tokens. Join segments with `/`.
- Build `<unsorted_template>` by prepending `_unsorted` and keeping non-date segments after Section 5 collapse.

Example:
```text
{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}/<filename> ; _unsorted/{camera_model}/{media_type}/<filename>
```

### Parsing and `ADR-010` preflight comparison
- `ReceiptPathSchemeParser` and `ImportPathScheme.parseReceiptPathSchemeString(_:)` parse both legacy v1 strings and canonical `{token}` strings into `FolderTemplate`.
- `ArchivePathSchemeEvaluator` compares parsed `FolderTemplate` values for structural equality when both parse. It falls back to raw string equality for unknown future formats.
- **Cross-Mac recovery in `Fyluro.app`.** When an archive uses a custom template not saved in the local `PathTemplates.json`, `Fyluro.app` parses it from the receipt. The Setup notice offers **"Use Archive's Scheme for This Import"** for that run only (`I-10`), leaving Settings unchanged.
- **CLI behavior on custom-template archives.** The CLI exposes only v1 flags. `ADR-010` blocks a mismatched real run against a custom-template archive before any write (`I-9`). The error explains that the archive uses an app-only custom scheme and directs the user to `Fyluro.app` or `--allow-path-scheme-change`.
- **No new receipt fields.** Saved UI preset names are never stored as scheme identity. Renaming a preset never causes a mismatch.

## 10) Persistence, Presets, Migration, and App UX (App-Only)

### Built-in presets (read-only)
- Express all built-in layouts in the same `FolderTemplate` model. Do not maintain a second rendering path.
- Include all 12 v1 schemes (default: `{YYYY}/{YYYYMM}/{camera_model}/{media_type}`).
- Include common day and flat presets, such as `{YYYY}/{YYYY}-{MM}-{DD}/{camera_model}/{media_type}` and `{YYYY}/{YYYY}-{MM}-{DD}/{media_type}`.
- Users can duplicate any built-in preset to edit a custom copy.

### Storage (`PathTemplates.json`)
- Location: `~/Library/Application Support/Fyluro/PathTemplates.json`.
- `Fyluro.app` is the sole writer. Never write template files to destination drives (`I-9`).
- JSON schema (`schemaVersion: 1`): array of entries with `id` (UUID), `name` (String), `template` (canonical token string), and `pinned` (Bool).
- Write files atomically (`.atomic`).
- **Corrupt or unreadable file handling** (matches `CameraCatalog.json` in `ROL-6` Section 6):
  - Never abort ingest.
  - Show a warning banner in `Settings > Paths`.
  - Move the corrupt file aside as `PathTemplates.corrupt-<timestamp>.json` before the first write.
- Provide explicit Export and Import JSON actions. Do not add automatic iCloud sync in v1.
- Test seams: `FYLURO_PATH_TEMPLATES_PATH` environment variable and isolated storage under `LauncherDevHooks`.

### Migration from `LauncherPathSchemeMemory`
On first launch after upgrade, convert stored v1 preferences (`chronologicalLayout`, `includeCameraFolder`, `splitPhotoCompression`) into the matching `FolderTemplate`. Existing users keep identical paths.

### Editor and preview UX (native macOS HIG)
- **`Settings > Paths`:** Use a structured token bar, not a free-form text box. Provide segment dividers (`/`), an 8-token palette, quick-insert chips (`YYYY-MM`, `YYYY-MM-DD`), a separator picker (`-`/`_`), and pin/rename/duplicate/delete/import/export actions.
- **Validation feedback:** Show inline messages for rule violations (for example, a missing date token).
- **Live sample tree:** Render previews through `DestinationPathPlanner`, never hardcoded strings. Use 5 fixed sample items: 1 RAW photo, 1 JPEG photo, 1 video with sidecar, 1 standalone audio file, and 1 undated photo.
- **Main window Setup view:** Keep folder template selection in `Settings > Paths`. Show the `ADR-010` mismatch banner when the archive uses another scheme. Show the Film Mode `{DD}` notice when active. Show a collapsible planned folder tree after Scan with file counts, byte totals, `-1` renames, and skipped duplicates.

## 11) Architecture Boundaries (`ADR-009`) and Verification Plan

### Module responsibilities
- **`FyluroCore` (pure, no I/O):** `FolderTemplate` value types, throwing validation, parser/serializer, legacy v1 mapping, `DestinationPathPlanner` rendering, and `ADR-010` structural comparison.
- **`FyluroEngine` (imperative shell):** Snapshot chosen `FolderTemplate` at run start (`I-10`), log `path_scheme` in receipts (`I-6`), and run `ADR-010` preflight checks before creating receipts or staging (`I-9`).
- **`fyluro` CLI:** Keep v1 flags. Format mismatch errors clearly when an archive uses an app-only custom scheme.
- **`fyluroLauncher` (`Fyluro.app`):** `PathTemplates.json` store, migration, `Settings > Paths` editor, Film Mode `{DD}` notice, and planned folder tree.

### Required tests
- **`FyluroCore` property tests (fixed seed):**
  - Parse/serialize round-trip for valid templates and rejection of invalid templates.
  - Exact path and receipt string parity for all 12 v1 schemes.
  - `I-9` sanitization, 255-byte Unicode boundary cap, and reserved-name rejection.
  - Conditional collapse hygiene (no leading, trailing, or doubled separators; no empty segments).
  - `_unsorted` derivation, standalone Audio prefix derivation, and sidecar directory inheritance.
- **`IngestSimulationTests`:**
  - Custom template ingest and idempotent rerun duplicate detection (`I-2`).
  - Film Mode rendering `DD` and `YYYYMMDD` with day `01`.
  - `ADR-010` cross-Mac recovery from a custom-template receipt and CLI rejection of a custom-template archive (`I-9`).
- **`LauncherAppE2E*` and HIG tests (`--with-hig`):**
  - `PathTemplates.json` migration, corrupt-file backup, `Settings > Paths` editing, Film Mode `{DD}` notice, and planned folder tree.

## 12) Verbatim `ROL-6` Amendments (Apply in `ST-20` Slice 1)

Apply these exact edits to `docs/ROL-6-spec-and-invariants.md` when `ST-20` Slice 1 lands.

### Section 4 — Final library schema
Replace the bullet list under `### Final library schema` with:
```markdown
- Built-in v1 hierarchy: `<DEST>/<chronological>/<camera?>/<media>/<compression?>/<filename>`
  - `chronological` is mandatory and selectable:
    - `YYYY/YYYYMM` (default)
    - `YYYY/MM`
    - `YYYY`
  - `camera` is optional (default enabled).
  - `media` is mandatory: `Photos`, `Videos`.
  - `compression` is optional and photo-only (default disabled): `RAW`, `Non-RAW`.
- App-only custom folder schemes (`ST-20`, `ADR-011`):
  - Users can compose folder templates in `Fyluro.app` from 8 allowlisted tokens (`YYYY`, `MM`, `DD`, `YYYYMM`, `YYYYMMDD`, `camera_model`, `media_type`, `raw_split`) and separators `-` or `_`.
  - Every custom template requires at least one capture-date token.
  - `raw_split` is photo-only and collapses on videos and audio.
  - No free-form literal text is allowed. All 12 v1 schemes remain built-in presets with identical output paths.
  - The CLI keeps v1 flags only.
- RAW classification rule (when `raw_split` is included):
  - if photo extension is in RAW allowlist, route to `RAW`
  - otherwise route to `Non-RAW`
- The final filename is the source filename. The only change is a collision suffix (Section 7).
```

### Section 4 — Audio (v1 exception)
Replace the first bullet under `### Audio (v1 exception)` with:
```markdown
- `<DEST>/<chronological>/audio/<filename>`
- For custom templates, `<chronological>` keeps only the template's date tokens after collapsing non-date segments.
```

### Section 4 — Unsorted fallback
Replace `### Unsorted fallback` with:
```markdown
### Unsorted fallback
If timestamp cannot produce a valid year/month bucket:
- Prepend `_unsorted` and evaluate the remaining non-date segments with empty-segment collapse:
  - v1 example: `<DEST>/_unsorted/<camera?>/<media>/<compression?>/<filename>`
  - Custom example: `<DEST>/_unsorted/<camera_model>/<media_type>/<filename>`
  - Audio: `<DEST>/_unsorted/audio/<filename>`
```

### Section 5 — Capture date source of truth (Film Mode note)
Append to photo priority item `0. Film Mode override`:
```markdown
When a custom template includes `DD` or `YYYYMMDD`, Film Mode renders day as `01` because Film Mode stores year and month only. The app shows an inline notice on Setup.
```

### Section 5 — Sidecar transfer rules
Append to `Sidecar transfer rules`:
```markdown
- Sidecars always inherit the exact resolved final directory of their associated primary media file. They never evaluate template tokens independently.
```

### Section 10 — Receipt contents
Append to the `path_scheme` summary bullet:
```markdown
For the 12 v1 schemes, `path_scheme` keeps the exact legacy string. For custom templates, `path_scheme` uses canonical `<dated_template>/<filename> ; <unsorted_template>/<filename>` with `{token}` identifiers.
```

### Section 11 — Path-scheme preflight
Append to `#### Path-scheme preflight`:
```markdown
- When both stored and chosen `path_scheme` values parse as `FolderTemplate`, preflight compares them structurally. Unknown future formats compare by raw string.
- If the CLI targets an archive created with an app-only custom template, preflight blocks a real run before any write (`I-9`) and directs the user to `Fyluro.app` or `--allow-path-scheme-change`.
```

### Section 12 — Behavior to test map
Add row to `### Behavior to test map`:
```markdown
| Custom folder schemes (`ST-20`, `ADR-011`) | 4, 5, 10, 11 | `FolderTemplate` property tests, `Tests/FyluroEngineTests/IngestSimulationTests.swift`, `LauncherAppE2E*` |
```
