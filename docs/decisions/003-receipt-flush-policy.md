# ADR-003: Boundary and Periodic Flushing for the Receipt Journal

- **Date:** 2026-11-15
- **Status:** Accepted
- **Area:** Receipts / Storage
- **Affects:** `ReceiptWriter`, `ROL-6` Section 10, `ST-14`
- **Legacy ID:** ADR 0003

## Context

`ReceiptWriter` called `fsync(fd)` after every appended NDJSON line. A 5,000-file ingest emits roughly 30,000 events, causing 30,000 serialized disk flushes. On macOS, `fsync(fd)` also does not flush the drive's hardware write cache (only `fcntl(F_FULLFSYNC)` does).

## Decision

- Keep `write()` immediate for every receipt event so live readers see events at once.
- Stop calling `fsync(fd)` per event line.
- Flush with `fsync(fd)` at phase boundaries, after post-phase event loops, on `ERROR` events, and every 2 seconds during long phases.
- Flush `SESSION_FINISHED` with `fcntl(fd, F_FULLFSYNC)` on Darwin (falling back to `fsync(fd)` on `ENOTSUP`, `EINVAL`, or `ENOTTY`).
- Buffer unflushed lines in memory so a flush failure replays them to the local fallback receipt.

## Consequences

- Removes roughly 99% of receipt flushes while keeping `SIGKILL` crash safety via the OS page cache.
- Sudden power loss or drive unplug can lose at most 2 seconds of mid-run lines, which is safe because Fyluro does not resume crashed runs (`ROL-6` Section 11).
- Post-phase loops still call `write()` per event; batching those writes is tracked in `ST-14`.
