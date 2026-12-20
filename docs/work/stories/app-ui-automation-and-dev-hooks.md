# ST-23: Interactive App UI Automation and Gated Dev Hooks

**Status:** `open` (needs owner decisions Q1 to Q4)
**Raised:** 2026-12-20 · **Type:** Tooling, launcher testability, and UI automation
**Spec / Invariants:** I-1, I-2, I-5, I-6, I-9 (no product behavior change; hooks must never bypass invariants)
**Related:** [run-dev-app.sh](../../../scripts/run-dev-app.sh), [app-e2e-launcher-test.sh](../../../scripts/app-e2e-launcher-test.sh), [release-app-smoke-test.sh](../../../scripts/release-app-smoke-test.sh), [build-e2e-fixtures.py](../../../scripts/build-e2e-fixtures.py), [FyluroLauncherApp.swift](../../../Sources/fyluroLauncher/FyluroLauncherApp.swift), [LauncherContentView.swift](../../../Sources/fyluroLauncher/LauncherContentView.swift), [LauncherViewModelActions.swift](../../../Sources/fyluroLauncher/LauncherViewModelActions.swift), [UI-S6](../../ui-overhaul/story-6-accessibility-finish.md), [UI-S3](../../ui-overhaul/story-3-import-states.md).

## Why this story exists

Fyluro tests launcher logic in-process through `LauncherAppE2ETests` ([app-e2e-launcher-test.sh](../../../scripts/app-e2e-launcher-test.sh)).
[release-app-smoke-test.sh](../../../scripts/release-app-smoke-test.sh) launches the packaged app only for a 5-second clean-launch check.
Neither check opens the real window, navigates screens, or verifies an end-to-end UI flow.

Today, four gaps block repeatable window-server UI walks in Fyluro:

1. **No compile-time dev hooks:** `Sources/fyluroLauncher/` cannot accept fixture source and destination paths or isolated test state at launch.
2. **No `.accessibilityIdentifier(...)` tags:** Launcher views have no stable accessibility IDs for automated UI scripts to target controls.
3. **Minimal keyboard navigation:** The app defines only `.defaultAction`, `.cancelAction`, and `⌘N` (New Window).
4. **Partial `UserDefaults` isolation:** Most launcher stores accept an injected `UserDefaults`, but `LauncherViewModel.showThroughputGraph` reads `UserDefaults.standard` directly.

## Guardrails and constraints

- **Zero Release impact:** Gate all dev hooks behind a compile-time flag (`FYLURO_DEV_HOOKS`) so Release builds (`swift build -c release`) strip them completely.
- **Single audit point:** Read all `FYLURO_DEV_*` environment variables through one `LauncherDevHooks.swift` file in `Sources/fyluroLauncher/`.
- **Invariants stay enforced:** Dev hooks may set up fixture paths, isolate defaults, or emit test logs. They must never bypass `I-1` to `I-10` or skip verification (`I-5`).
- **Sandbox awareness:** `Fyluro-dev.app` ([run-dev-app.sh](../../../scripts/run-dev-app.sh)) is unsandboxed, so dev UI walks do not test App Sandbox bookmarks or `NSOpenPanel` entitlements. Keep [release-app-smoke-test.sh](../../../scripts/release-app-smoke-test.sh) and manual checks on the sandboxed Release bundle.
- **Reuse synthetic fixtures:** Reuse [build-e2e-fixtures.py](../../../scripts/build-e2e-fixtures.py) (`--synthetic`, `ST-16`) for test cards instead of adding new media fixtures.

## Decisions to confirm before you write code

1. **Q1 (Compile gate):** Use an explicit `-Xswiftc -DFYLURO_DEV_HOOKS` flag in dev/test build scripts, or use `#if DEBUG`?
   *Recommendation:* Use `FYLURO_DEV_HOOKS`. Plain debug builds stay clean unless the script opts in.
2. **Q2 (Drive mechanism):** Build a System Events UI-walk script (`scripts/ui-walk.sh`, needs Accessibility permission), an in-app self-test mode (no Accessibility permission), or both?
   *Recommendation:* Start with a small `scripts/ui-walk.sh` plus dev hooks for interactive visual and flow testing. Add an in-app self-test later only if CI needs headless UI runs.
3. **Q3 (State isolation):** Should dev UI walks run against a temporary `UserDefaults` suite (passed via `FYLURO_DEV_DEFAULTS_SUITE`) so they never change `Fyluro-dev` preferences?
   *Recommendation:* Yes. Inject the suite into all launcher stores, including `LauncherViewModel.showThroughputGraph`.
4. **Q4 (Keyboard shortcuts):** Add keyboard shortcuts for main actions (Choose Source, Choose Destination, Film Mode, Open Receipt) in this story, or keep them in [UI-S6](../../ui-overhaul/story-6-accessibility-finish.md)?
   *Recommendation:* Add `.accessibilityIdentifier(...)` tags here, and keep user-facing keyboard shortcuts aligned with [UI-S6](../../ui-overhaul/story-6-accessibility-finish.md) and macOS HIG.

## Proposed slices

### Slice 1 — `LauncherDevHooks` and state isolation
- Add `Sources/fyluroLauncher/LauncherDevHooks.swift` gated by `#if FYLURO_DEV_HOOKS`.
- Support `FYLURO_DEV_SOURCE`, `FYLURO_DEV_DESTINATION`, `FYLURO_DEV_DEFAULTS_SUITE`, and optional `FYLURO_DEV_STATE_LOG`.
- Wire `prepareDefaultsOnLaunch()` in [LauncherViewModelActions.swift](../../../Sources/fyluroLauncher/LauncherViewModelActions.swift) to apply hook paths only when present.
- Route `LauncherViewModel.showThroughputGraph` through the injected `UserDefaults` instead of `UserDefaults.standard`.
- Update [run-dev-app.sh](../../../scripts/run-dev-app.sh) with an optional `--dev-hooks` flag that passes `-Xswiftc -DFYLURO_DEV_HOOKS`.

### Slice 2 — Stable accessibility identifiers
- Add `.accessibilityIdentifier(...)` to primary controls across `LauncherContentView`, `LauncherSetupViews`, `LauncherFilmModeSheet`, and `LauncherSettingsViews` (source/destination actions, Import, Stop, Film Mode toggle/sheet, Settings tabs, Open Receipt).
- Keep identifiers internal and stable; coordinate VoiceOver labels with [UI-S6](../../ui-overhaul/story-6-accessibility-finish.md).

### Slice 3 — `scripts/ui-walk.sh`
- Build `Fyluro-dev.app` with `--dev-hooks` and generate synthetic fixtures if absent.
- Launch `Fyluro-dev.app` with temp source, destination, and isolated defaults suite.
- Drive core flows (setup -> Film Mode sheet -> Import -> Complete -> Settings) via System Events.
- Verify on-disk outputs (verified library files, NDJSON receipt, untouched source card for `I-1`).
- Document the Accessibility permission requirement and keep the script out of default T1/T2 headless gates.

## Verification

- Confirm `swift build -c release` compiles with zero hook code active.
- Run `scripts/test-quiet.sh --tier t1` and `scripts/check-architecture.sh --with-hig`.
- Run `scripts/ui-walk.sh` manually on a desktop session with Accessibility permission enabled.
- Run `scripts/release-app-smoke-test.sh --version <v> --with-launcher-check` after touching launcher startup files (`AGENTS.md`).
