# Architecture Decision Records

Read this index before architectural or cross-cutting changes. Open `docs/decisions/NNN-slug.md` only when full context is needed. Never renumber old ADRs.

| ID | Summary | Area | Status | Affects |
| :--- | :--- | :--- | :--- | :--- |
| [ADR-001](decisions/001-no-verification-opt-out.md) | Keep post-copy verification mandatory with no ledger skip | Verification / Engine | Accepted | `StagingCopyEngine.swift`, `ROL-6` §3, §8, §11 |
| [ADR-002](decisions/002-camera-labels-experimental-setting.md) | Gate camera labels behind experimental app-only setting | Camera Catalog / App | Accepted | `Fyluro.app`, `IngestRequest.swift`, `ROL-6` §6 |
| [ADR-003](decisions/003-receipt-flush-policy.md) | Flush receipts at boundaries, errors, and 2s intervals | Receipts / Storage | Accepted | `ReceiptWriter`, `ROL-6` §10, `ST-14` |
| [ADR-004](decisions/004-app-sandbox-with-ad-hoc-signing.md) | Enable App Sandbox with ad-hoc signing; keep CLI unsandboxed | Security / Distribution | Accepted | `Fyluro.app`, `fyluro` CLI, `ROL-6` §3 |
| [ADR-005](decisions/005-hardware-verification-cache-bypass.md) | Use two-pass batch copy and verify with `F_NOCACHE` and `F_FULLFSYNC` | Verification / Storage | Accepted | `StagingCopyEngine.swift`, `IngestRequest.swift`, `ROL-6` §3, §8–10, `ST-18` |
| [ADR-006](decisions/006-macos-13-minimum-deployment-target.md) | Keep macOS 13 as minimum deployment target for UI overhaul | UI / Platform | Accepted | `Package.swift`, `Fyluro.app`, `docs/archive/stories/ui-overhaul/` |
| [ADR-007](decisions/007-shared-camera-folder-names.md) | Allow multiple camera codes to share one library folder name | Camera Catalog / Library | Accepted | `Fyluro.app`, `ROL-6` §6 |
| [ADR-008](decisions/008-single-parallel-copy-stream-in-app.md) | Lock app to `max_parallel_copies = 1`; keep CLI flag | Storage / Performance | Accepted | `Fyluro.app`, `fyluro` CLI, `IngestRequest.swift`, `ROL-6` §10 |
| [ADR-009](decisions/009-functional-core-ratchet-compliance.md) | Use functional core, imperative shell; reach compliance with a ratchet | Architecture / Process | Accepted | `AGENTS.md`, `FyluroCore`, `FyluroEngine`, `scripts/check-architecture.sh` |
| [ADR-010](decisions/010-path-scheme-mismatch-preflight-and-cache.md) | Guard against path-scheme mismatches using receipts and a local cache | Preflight / Receipts / Storage | Accepted | `FyluroCore`, `FyluroEngine`, `fyluro` CLI, `Fyluro.app`, `ROL-6` §9–12 |
| [ADR-011](decisions/011-tokenized-custom-folder-schemes.md) | Use closed-allowlist tokenized custom folder schemes (app-only editor) | Path Planning / App / Receipts | Accepted | `FyluroCore`, `FyluroEngine`, `fyluro` CLI, `Fyluro.app`, `ROL-6` §4–5, §10–12, `ST-20` |
| [ADR-012](decisions/012-live-hash-pre-copy-duplicate-skip.md) | Skip confirmed duplicates before staging using live SHA-256 | Verification / Planning / Storage | Accepted | `FyluroCore`, `FyluroEngine`, `fyluro` CLI, `Fyluro.app`, `ROL-6` §3, §5, §7–12, `ADR-001`, `ST-25` |
| [ADR-013](decisions/013-capability-b-same-volume-organize.md) | Separate same-volume Organize workflow using atomic moves and rollback | Catalog Placement / Storage | Proposed | `FyluroCore`, `FyluroEngine`, `fyluro` CLI, `Fyluro.app`, `ROL-6` §1, §3–4, §7–8, §10–11, `ST-21`, `ST-27` |
