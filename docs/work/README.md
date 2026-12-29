# Work Index

This folder is the entry point for current bugs and future work in Fyluro.
The product source of truth is [ROL-6-spec-and-invariants.md](../ROL-6-spec-and-invariants.md).
Process rules are in [AGENTS.md](../../AGENTS.md).

## Where each type of work lives

- **Current bugs and known gaps:** [bugs.md](bugs.md)
- **Planned features and future work:** [stories.md](stories.md)
- **Large investigations:** `docs/investigations/` (linked from [bugs.md](bugs.md))
- **Large multi-ticket stories:** `docs/work/stories/` and `docs/ui-overhaul/` (linked from [stories.md](stories.md))

## Status values

- `open`: Confirmed or potential work that has not started.
- `in-progress`: Work is active on a branch.
- `blocked`: Work waits on an owner decision or external dependency.
- `deferred`: The owner chose not to work on this item now.
- `accepted`: The owner accepted the current behavior with no change.
- `parked`: Future idea or backlog item that is not scheduled.
- `done`: Work is complete and merged.

## Active bugs (quick view)

See [bugs.md](bugs.md) for full details, deferred gaps, and fixed bugs.

| ID | Summary | Status | Needs decision |
| --- | --- | --- | --- |
| KI-5 | Stop Import is slow during the scan | `open` | Yes (approve Option A in [INV-1](../investigations/INV-1-stop-import-latency.md)) |
| KI-6 | One inventory row can cover files with different camera model codes | `open` | Yes (fix vs remove feature) |
| KI-15 | Film Mode temp name exceeds 255 bytes on long filenames | `open` | No |
| KI-16 | Commit aborts when destination path uses `/private/var` or `/private/tmp` | `open` | No ([INV-2](../investigations/INV-2-ui-flow-checks-and-commit-path-mismatch.md)) |

## Active and blocked stories (quick view)

See [stories.md](stories.md) for parked ideas, backlog links, and closed stories.

| ID | Story | Status | Needs decision |
| --- | --- | --- | --- |
| UI-S6 | UI Overhaul: Accessibility and finish | `in-progress` | No (decisions confirmed; Finding 4 complete) |
| UI-S3 | UI Overhaul: 2 deferred visual checks | `deferred` | No |
| ST-1 | Film Mode metadata strategy | `blocked` | Yes (Q1 to Q8 in [film-mode-metadata-strategy.md](stories/film-mode-metadata-strategy.md)) |
| ST-8 | Hardware-verified storage writes (fsync and cache bypass) | `done` | No |
| ST-14 | Receipt write batching for post-phase bursts | `open` | Yes (benchmark after `ADR-003` in [stories.md](stories.md#st-14-receipt-write-batching-for-post-phase-bursts)) |
| ST-23 | Interactive app UI automation and gated dev hooks | `done` | No |
| ST-20 | Custom path engine and preset templates | `done` | No |
| ST-24 | Path-scheme mismatch preflight guard and local per-folder cache | `done` | No |
| ST-25 | Live-hash pre-copy duplicate skip (incremental ingest) | `done` | No |
| ST-15 | GitHub Actions public release pipeline | `done` | No |
| ST-16 | Clean-clone synthetic E2E fixtures for public contributors and CI | `done` | No |
| ST-28 | Duplicate logic audit follow-ups (bug fixes and consolidation) | `open` | Yes (see [stories.md](stories.md#st-28-duplicate-logic-audit-follow-ups)) |

## How to add or update work

1. Add bugs to [bugs.md](bugs.md) with the next `KI-N` ID.
2. Add features and future work to [stories.md](stories.md) with the next `ST-N` ID.
3. Put a separate file in `docs/investigations/` or `docs/work/stories/` only when an item needs long evidence or many tickets, then link it.
4. Keep the quick-view tables above in sync when an active item changes status.
