# AGENTS.md

Working rules for Fyluro.
The product source of truth is `docs/ROL-6-spec-and-invariants.md`.
If this file and the spec disagree, the spec wins. Stop and ask the user.
User-facing documentation lives in the sibling `fyluro-site` repository (`content/docs/`) and must stay aligned with product behavior.
Architecture: Fyluro is app-first. The CLI shares the engine as a secondary interface. Some features are app-only.
Priority: Data integrity (`I-1` to `I-10`) > storage medium safety > raw speed (spec Section 1).

## Non-Negotiable Invariants

Spec Section 3 holds the full wording and known limitations.
Refer to invariants by ID only. Do not copy full wording into other files.
Invariant changes require user approval and a spec update in the same commit.

- I-1. Never change the source card.
- I-2. Never overwrite the library.
- I-3. Route every file through staging in a fixed order.
- I-4. Preserve embedded metadata (only exception: Film Mode).
- I-5. Never disable or skip verification.
- I-6. Always write the receipt.
- I-7. Keep evidence on a failed run.
- I-8. Preserve filesystem dates.
- I-9. Write only to allowed places.
- I-10. Lock the path strategy at run start.

## Work Loop

### Code or behavior changes
1. Read the applicable sections of `docs/ROL-6-spec-and-invariants.md` and name them.
2. Stop and ask the user if the task conflicts with the spec or an invariant.
3. Settle open questions before you write code.
4. Update the spec in the same commit with user approval if behavior changes.
5. Build the smallest safe change. Prefer `IngestSimulationTests` and e2e tests (`LauncherAppE2E*`, `scripts/*e2e*-test.sh`).
6. Use `scripts/test-quiet.sh --filter <Suite>` or `--changed` during edit cycles (T0). Run `scripts/test-quiet.sh --tier t1` and `scripts/check-architecture.sh` before each commit (T1). Add `--with-hig` when `Sources/fyluroLauncher/` changes.
7. Run `scripts/release-app-smoke-test.sh --version <v> --with-launcher-check` if you change launcher startup, source detection, or scan-on-launch (`LauncherViewModelActions.swift`, `LauncherVolumeDefaults.swift`, `LauncherContentView.swift`).
8. Include a "Spec check" note in your chat reply with the spec sections used.
9. Run T2 checks once before you push to `origin/main` if `Sources/` or `Package.swift` changed. Run `scripts/test-quiet.sh --tier t2`. Also run `scripts/run-e2e-tests.sh --quiet` if `Sources/FyluroEngine/`, `Sources/fyluro/`, or `Package.swift` changed. Run `scripts/app-e2e-launcher-test.sh` if only `Sources/fyluroLauncher/` changed. Release tags (T3) run full `swift test`, full `scripts/run-e2e-tests.sh`, and `scripts/release-app-smoke-test.sh`.

### Other tasks
- **Tooling, test script, or build:** Settle open questions and build the smallest safe change. Run `swift test` or changed scripts. Skip "Spec check" if no spec section applies.
- **Docs only:** Read the spec only if the doc describes product behavior. Skip `swift test` and `scripts/run-e2e-tests.sh`.
- **Questions, reviews, or investigations:** Do not edit files or run build or test commands unless asked.
- **Work tracking:** Read `docs/NOW.md` first when you select work, check open bugs, or update ticket status. See `docs/BACKLOG.md` for unbuilt ideas.

### Commits
- Make one commit per ticket or logical change. Stage only changed files.
- Use a conventional prefix (`feat:`, `fix:`, `refactor:`, `test:`, `docs:`, `chore:`) with scope and intent.
- Do not add `Co-Authored-By` or other attribution lines.
- When you finish a story or ticket, suggest a commit message in your chat reply. Use the format above.

## Architecture (Functional Core, Imperative Shell)

See ADR-009. Dependencies point inward only: interfaces -> `FyluroEngine` -> `FyluroCore`.
- `FyluroCore`: pure domain. Value types, enums, planners, parsers, and state transitions. No I/O.
- `FyluroEngine`: imperative shell. Filesystem, AVFoundation, ImageIO, clocks, receipts, and logging.
- `fyluro`, `fyluroLauncher`: interfaces. Parse input, call the engine, and show output. No domain rules.

Rules:
- Write state transitions as pure functions: `(State, Event) -> State` (or `throws`).
- Do side effects in the shell, after the transition returns.
- Give decoders bytes or a read-only byte source. Do not give them file paths.
- Add a protocol only at a real seam (filesystem, clock, volume). Do not add protocols for one implementation.

## Domain Modeling

- Model each lifecycle as an `enum` with associated values. Do not add `Bool` flags for state.
- Make every state machine explicit. Define valid states and transitions in code.
- Use spec terms for types, cases, and events. Do not add synonyms.
- Wrap rule-bearing primitives in a `struct` with a throwing `init` that validates the value.
- Use `let`, `struct`, and `enum` in `FyluroCore`. Make domain types `Sendable`.

## Compiler Gates

- Do not use `default:` in a `switch` over a Fyluro enum. The compiler must flag new cases.
- Use `@unknown default` only for Apple SDK enums.
- Do not add compiler warnings.
- Do not add `try!`, `as!`, or force unwraps in `Sources/`. Tests can use them.
- Add `@unchecked Sendable` or `nonisolated(unsafe)` only with a comment that explains why it is safe.

## Contracts

Treat these as locked contracts: the spec, the receipt format, CLI flags and exit codes, and the library layout.
To change a contract, update the spec or ADR first. Get user approval. Then write code.

## Tests

- Pure core: write property tests with a fixed seed. State invariants as properties (for example, I-2 and I-9 for path planners).
- Shell: write black-box tests through `IngestSimulationTests` and e2e scripts.
- Make every test prove a behavior. Do not add tests that mirror code or check trivial defaults.
- Keep existing example tests. Delete one only when a property test covers the same behavior.

## Test Economics and Kill Criteria

- Use `scripts/test-quiet.sh` instead of raw `swift test` to protect the token budget.
- Allow at most 1 full T1 or T2 run per commit. Use `--filter` between edits.
- Do not read `Tests/e2e-ingest-matrix.md` in full unless you change matrix rows.
- Do not add a CLI or App E2E scenario when `IngestSimulationTests` proves the same invariant without an OS boundary.
- Gate benchmarks over 1 second behind environment flags.
- Do not add unconditional `print()` calls in tests. Gate diagnostic output behind `FYLURO_VERBOSE_TESTS=1`.
- Stop after 2 consecutive failures of the same test. Do not rerun without a new hypothesis. Read the failing code path and report the root cause.

## Plan Handshake

Post a plan and wait for approval before you change any of these:
a state machine, a module boundary, a contract, or more than 5 files.
The plan lists: affected modules, states and transitions, invariants (I-n), and tests.
Work on one vertical slice per session.

## Boy Scout Rule (Incremental Compliance)

- New code: follow all the rules above.
- Changed code: fix only the types and functions that you change.
- Other code: do not refactor it.
- Put cleanup in a separate `refactor:` commit before the behavior commit.
- Do not refactor an invariant guard in the same commit as a behavior change.
- If the cleanup is larger than the change itself, stop. Log it in `docs/NOW.md` or `docs/BACKLOG.md` and ask the user.
- Run `scripts/check-architecture.sh`. Violation counts must not go up.
- When you remove a violation, run `scripts/check-architecture.sh --update` in the same commit.

## Code Comments

Explain why code exists, not what it does.
Keep or add only:
- Invariant guards (`I-1` to `I-10`).
- Hardware and OS workarounds (`F_NOCACHE`, `fsync`, sandboxing, macOS API bugs).
- Binary layout rules (byte offsets, box types, endianness in metadata decoders).
- Non-obvious edge cases and regression-test reasons.

## UI Design

Follow Apple's macOS Human Interface Guidelines (HIG) for all app UI.
Use native macOS controls, button placement, and window patterns instead of iOS patterns.

## Writing Style (ASD-STE100)

Write all new or edited docs and all chat replies in ASD-STE100:
- Keep sentences short (steps: <= 20 words; descriptions: <= 25 words).
- Put one idea in each sentence.
- Use active voice and imperative verbs for steps.
- Use one word for one meaning. Avoid idioms.
- Do not rewrite old docs without a request.
- Always enrich technical descriptions, plans, and summaries with concrete user impact (speed, memory, storage safety, or behavior).

## Architecture Decisions (ADRs)

- Read `docs/decisions.md` before architectural or cross-cutting changes. Open `docs/decisions/NNN-slug.md` only when full context is needed.
- Record new architectural, boundary, or cross-cutting product decisions as `docs/decisions/NNN-slug.md` (`ADR-NNN`) with one row in `docs/decisions.md`.
- Never renumber old ADRs. Mark a superseded ADR in place with `Superseded by ADR-M`.

## Project Tracking

Use folder-as-status tracking under `docs/`:
- Read `docs/NOW.md` first before you start or select work.
- Log new bugs directly in `docs/NOW.md`. Do not add loose bug-report files in `docs/`.
- Keep genuinely unbuilt ideas in `docs/BACKLOG.md`.
- Create a spec in `docs/active/<id>-<slug>.md` only when implementation starts (or for a parked spec with open design decisions).
- Move finished specs to `docs/archive/stories/` and closed reports or audits to `docs/archive/reports/` in the same commit. Update `docs/NOW.md` in that commit.

## References (load only when needed)

- **Decision log:** See `docs/decisions.md` for the index and `docs/decisions/` for individual records.
- **Scripts:** Run `ls scripts/` for dev, fixture, e2e, and release scripts. Every script accepts `-h`.
