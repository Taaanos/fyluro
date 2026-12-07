# ADR-001: No Opt-Out for Post-Copy Verification, No Incremental Skip Based on Persisted State

- **Date:** 2026-07-13
- **Status:** Accepted
- **Area:** Verification / Engine
- **Affects:** `StagingCopyEngine.swift`, `SourceScanMetadataCache.swift`, `ROL-6` Sections 3, 8, 11
- **Legacy ID:** ADR 0001

## Context

Users who offload cards daily without clearing them see Fyluro re-copy and re-verify existing files. We evaluated two speed shortcuts and rejected both:

- **User opt-out or lighter hash:** Verification catches silent, same-length bit corruption on flash media. The cost is I/O (a full second read), not CPU hashing. A lighter hash saves almost no time, and skipping verification removes the core product guarantee.
- **Incremental ledger or manifest skip:** Trusting stored `{path, size, mtime, hash}` state creates a trust gap if the destination changes outside Fyluro. Confirming the ledger requires re-reading and re-hashing the destination anyway.

## Decision

- Keep post-copy verification (full staged-file reread and SHA-256 compare before commit) mandatory on every copied file.
- Do not add any user setting or persisted ledger/manifest to skip verification or treat files as already verified.

## Consequences

- Repeat offloads from unemptied cards re-copy and re-verify every file. This is accepted safe behavior.
- Address slow-run perception by making progress and verified byte counts visible, not by skipping checks.
