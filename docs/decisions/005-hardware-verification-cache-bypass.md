# ADR-005: Two-Pass Batch Hardware Verification (`F_NOCACHE` and Single `F_FULLFSYNC` Barrier)

- **Date:** 2026-11-20
- **Status:** Accepted
- **Area:** Verification / Storage
- **Affects:** `StagingCopyEngine.swift`, `IngestRequest.swift`, `ROL-6` Sections 3, 8, 9, 10, `ST-18`
- **Legacy ID:** ADR 0005

## Context

`StagingCopyEngine` previously ran copy and verify inline per file without `F_FULLFSYNC` or `F_NOCACHE`, so macOS served verification reads from the RAM Unified Buffer Cache. Per-file `F_FULLFSYNC` avoids RAM caching but causes thousands of HDD head seeks and SSD write amplification on large cards.

## Decision

- Run `StagingCopyEngine` as a unified two-pass batch pipeline:
  1. **Pass 1 (Copy):** Stream-copy all planned files to staging with `F_NOCACHE` on staging write descriptors, hashing in memory.
  2. **Flush barrier:** Run `fcntl(fd, F_FULLFSYNC)` once on the destination volume (falling back to `fsync(fd)` on `ENOTSUP`, `EINVAL`, or `ENOTTY`).
  3. **Pass 2 (Verify):** Re-read all staged files with `F_NOCACHE` on read-back descriptors, verify SHA-256 and byte size, and check `shouldCancel()` per 1 MiB chunk.
- Gate cache bypass and the flush barrier behind `hardwareVerification: Bool = true` on `IngestRequest` (`I-10`), recorded in `SESSION_STARTED`.
- Leave source card reads buffered and do not expose a UI toggle or CLI flag yet (`ST-18`).
- Split the Launcher progress bar into Copy (`18% -> 52%`) and Verify (`52% -> 86%`) bands with live verified-item counters.

## Consequences

- Verification reads physical media across the whole batch without per-file head reversals.
- Silent corruption on an early file is detected in Pass 2 instead of immediately after that file; data safety is unchanged because no unverified file commits (`I-3`, `I-5`, `I-7`).
- Revisit if users request an HDD cache-bypass toggle (`ST-18`) or source reads evict active apps from RAM.
