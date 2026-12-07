# ADR-008: Lock App to Single Copy Stream (`max_parallel_copies = 1`)

- **Date:** 2026-11-26
- **Status:** Accepted
- **Area:** Storage / Performance
- **Affects:** `Fyluro.app`, `fyluro` CLI, `IngestRequest.swift`, `ROL-6` Section 10

## Context

Parallel writes cause slow head seeks on rotational HDDs, and USB bridges often hide medium properties. A single 1 MiB sequential stream already saturates an internal Mac SSD. This decision supersedes the 2026-11-16 parallel-copy UI decision.

## Decision

- Lock `Fyluro.app` to `max_parallel_copies = 1` and remove the parallel-copy Settings UI.
- Keep `--max-parallel-copies` (default `1`) in the `fyluro` CLI for advanced users and benchmarking.
- Keep IOKit destination medium detection in engine receipts (`SESSION_STARTED`).

## Consequences

- Protects rotational HDDs and unknown USB bridges from head-seek thrashing and avoids interleaved card reads and SSD write amplification.
- Keeps the app Settings UI simpler.
- Revisit if hardware benchmarks show a clear real-world speedup from parallel streams on removable cards and external SSDs without extra write amplification.
