# Backlog

Product source of truth: [ROL-6-spec-and-invariants.md](ROL-6-spec-and-invariants.md).
Live work and open bugs: [NOW.md](NOW.md).

This table lists only genuinely unbuilt ideas verified against the current codebase.
Items that are already shipped, superseded, or fixed appear under [Already Shipped (Pruned)](#already-shipped-pruned).

| ID | Idea | Status | Notes & Partial Overlaps |
| --- | --- | --- | --- |
| `ST-1` | Film Mode metadata strategy (RAW & XMP/EXIF options) | `blocked` | Waiting on owner Q1–Q8 in [ST-1](active/ST-1-film-mode-metadata-strategy.md). Subsumes `S-6` post-rewrite SHA-256 (Option E). RAW photos and photo sidecars already deduplicate (`ST-25`). |
| `ST-5` | Avoid regex re-scan in `EmbeddedVideoMetadataTextParser` | `parked` | Only Round 1 Finding 4 from [performance-audit-2026-07-16.md](archive/reports/performance-audit-2026-07-16.md) remains. Needs UTF-16 `NSRange` tests (`RT-P1-10`). |
| `ST-6` | Remaining E2E and red-team test coverage gaps | `parked` | Automate `E2E-037` (path-scoped dedup), CLI E2E check for `E2E-038` (`SystemDestinationIngestLockManager` already blocks concurrent runs and has unit tests), and unmapped spec rows in [e2e-ingest-matrix.md](../Tests/e2e-ingest-matrix.md). |
| `ST-17` | GitHub Actions PR/push CI and E2E pipeline | `parked` | Solo dev; revisit when PRs need checks. Release workflow already exists in [release.yml](../.github/workflows/release.yml). |
| `ST-18` | Settings UI toggle for `hardwareVerification` depth | `parked` | Engine flag (`ST-8`, `ADR-005`) already exists (`true` by default). Only Settings UI and warning copy remain. |
| `ST-19` | Sampled physical read-back on large files (> 64 MiB) | `parked` | Remaining unbuilt option in [ST-19](active/ST-19-incremental-speed-and-integrity-options.md). Option 0 shipped (`ST-25`); Option 1 is tracked in `ST-18`. |
| `ST-21` | Same-volume local folder organization via APFS `clonefile` | `parked` | [ST-21](active/ST-21-same-volume-local-folder-organization.md). Overlaps `ST-27`. Overlap guard (`KI-11`) and pre-copy duplicate skip (`ST-25`) already shipped. |
| `ST-22` | Preserve Finder tags and labels via `xattr` allowlist | `parked` | Depends on `ST-21`. Must strip system attributes (`quarantine`, `provenance`, `macl`) and handle exFAT `._*` sidecars. |
| `ST-26` | Standalone read-only archive verification (scrub from receipts) | `parked` | Re-read library files with `F_NOCACHE` against `_ingest_receipts/*.ndjson` hashes. Decide CLI vs. app surface first. |
| `ST-27` | Capability B: Same-volume atomic-move Organize workflow | `parked` | [ST-27](active/ST-27-capability-b-same-volume-organize.md) and proposed [ADR-013](decisions/013-capability-b-same-volume-organize.md). Alternative to `ST-21`. |
| `KI-3` (`S-4`) | Apply source dates before atomic rename in `StagingCommitEngine` | `deferred` | Owner-deferred (`2026-10-04`). `applySourceDates` still runs after `moveStagingToFinal`. Verify `renameatx_np` date preservation on APFS/HFS+/exFAT before changing. |

## Already Shipped (Pruned)

These items are complete, superseded, or closed. Do not re-file them.

### Shipped stories
- `ST-2` — Safe opt-in source volume eject after verified imports.
- `ST-4` — Rebrand, app icon, and visual identity.
- `ST-8` — Two-pass hardware verification (`F_NOCACHE` and `F_FULLFSYNC`). See [ST-8](archive/stories/ST-8-hardware-verification-cache-bypass.md).
- `ST-9` — Prevent idle sleep during ingest (`KI-9`).
- `ST-10` — Live mount detection and `.dmg` filtering (`KI-7`).
- `ST-11` — Graceful CLI signal handling (`SIGINT`, `SIGTERM`, `SIGHUP`).
- `ST-12` — Sanitize control and bidi characters in human CLI output (`RT-P2-04`).
- `ST-13` — Safe single copy stream default and IOKit HDD detection.
- `ST-14` — Receipt write batching (closed as not needed after zero-SSD-wear benchmark).
- `ST-15` — GitHub Actions public release pipeline. See [ST-15](archive/stories/ST-15-github-actions-ci.md).
- `ST-16` — Clean-clone synthetic E2E fixtures. See [ST-16](archive/stories/ST-16-synthetic-e2e-fixtures.md).
- `ST-20` — Custom path engine and preset templates. See [ST-20](archive/stories/ST-20-custom-path-engine.md).
- `ST-23` — Interactive app UI automation and gated dev hooks. See [ST-23](archive/stories/ST-23-app-ui-automation-and-dev-hooks.md).
- `ST-24` — Path-scheme mismatch preflight guard and local cache. See [ST-24](archive/stories/ST-24-path-scheme-mismatch-guard.md).
- `ST-25` — Live-hash pre-copy duplicate skip (incremental ingest). See [ST-25](archive/stories/ST-25-live-hash-pre-copy-duplicate-skip.md).
- `ST-28` — Duplicate logic audit consolidation. See [duplicate-logic-audit-2026-12-29.md](archive/reports/duplicate-logic-audit-2026-12-29.md).
- `UI-S0` to `UI-S6` — UI overhaul (foundations through accessibility and finish). See [ui-overhaul](archive/stories/ui-overhaul/README.md).

### Superseded or verified-resolved items
- `ST-3` (Setup-mistake prevention) — Superseded by `UI-S1` route panel, `ST-20` planned folder tree preview, `ST-24` path-scheme preflight guard, `KI-11` overlap guard, and `ST-25` Setup space estimate.
- `ST-7` (`.xmp` sidecar `-1.xmp` check) — Resolved. `PreCopyDuplicateSkipSimulationTests`, `FilmModeEndToEndTests`, and `DestinationPathPlannerTests` confirm identical `.XMP` sidecars deduplicate as `duplicate_not_copied`.
- `ST-19` Option 0 — Shipped as `ST-25` (`ADR-012`).
- `ST-21` Q6 (overlap guard) — Shipped as `KI-11` (`DirectoryPathOverlapValidator` in `IngestSession.run()`).
- `ST-21` Q7 (pre-copy duplicate skip) — Shipped as `ST-25`.
- Safety and optimization audit items — `S-1` to `S-3`, `S-5`, `S-6` (safe receipt reads and `KI-15` temp name), and `O-1` to `O-5` are fixed. See [safety-and-optimization-suggestions-2026-12-27.md](archive/reports/safety-and-optimization-suggestions-2026-12-27.md).
- Investigations — `INV-1` (scan cancellation, `KI-5`) and `INV-2` (`KI-16`, `sourceScanState`, `ui-walk.sh --quiet`/`-25211`, `UI-S6` AX audit) are closed.
- Fixed bugs — `KI-1` and `KI-4` to `KI-16`. See [legacy-bugs-log.md](archive/reports/legacy-bugs-log.md).
