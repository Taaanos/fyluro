# ADR-009: Functional Core, Imperative Shell with Ratchet Compliance

- **Date:** 2026-12-08
- **Status:** Accepted
- **Area:** Architecture / Process
- **Affects:** `AGENTS.md`, `Package.swift`, `Sources/FyluroCore`, `Sources/FyluroEngine`, `scripts/check-architecture.sh`

## Context

The owner adopted enterprise governance rules for LLM agents. The rules ask for hexagonal architecture, pure state transitions, algebraic data types, strict compiler gates, contract-first work, and architectural linting.
Full hexagonal ports add protocols with one implementation. This adds cost and no safety for a single-process macOS app.
The SwiftPM targets already have a core, a shell, and interfaces. `FyluroCore` still contains file I/O and SDK imports.
There is no budget for a full refactor now.

## Decision

- Use "functional core, imperative shell" instead of hexagonal architecture.
  - `FyluroCore`: pure domain. No I/O.
  - `FyluroEngine`: imperative shell. All I/O and SDK side effects.
  - `fyluro`, `fyluroLauncher`: interfaces. No domain rules.
- Model lifecycles as Swift enums with associated values. Do not add `Bool` state flags.
- Map TypeScript strict mode to Swift: no `default:` on Fyluro enums, no new warnings, no `try!` or `as!` in `Sources/`, and strict concurrency per target.
- Treat the spec, receipt format, CLI flags and exit codes, and library layout as locked contracts.
- Keep example and simulation tests. Add seeded property tests for pure code.
- Reach compliance with the Boy Scout rule: new code complies, changed code improves, other code stays.
- Enforce with `scripts/check-architecture.sh`. Violation counts in `scripts/architecture-baseline.txt` can go down and must not go up.

## Consequences

- No large refactor is necessary. Debt goes down with each change.
- The ratchet uses grep. It can miss violations and can match false positives. Code review stays necessary.
- The script cannot detect `default:` on Fyluro enums. Code review enforces that rule.
- Migration of `Package.swift` to tools version 6.2 with strict concurrency per target is a separate change. It needs a check of the CI toolchain first.
- Revisit if the app gets a second persistence or transport layer. Then hexagonal ports can give real value.
