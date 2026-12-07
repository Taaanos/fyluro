# ADR-004: Enable App Sandbox with Ad-Hoc Signing

- **Date:** 2026-11-17
- **Status:** Accepted
- **Area:** Security / Distribution
- **Affects:** `Fyluro.app`, `fyluro` CLI, `LauncherFolderDropResolver`, `ROL-6` Section 3
- **Legacy ID:** ADR 0004

## Context

`Fyluro.app` previously ran unsandboxed. We want the macOS app to access only folders that the user explicitly selects. The maintainer distributes `Fyluro.app` via GitHub Releases and Homebrew with ad-hoc signing (`codesign --sign -`) and no Developer ID certificate.

## Decision

- Sign `fyluro-launcher` (`Fyluro.app`) with App Sandbox, user-selected read/write access, and app-scoped bookmarks.
- Sign the bundled `Contents/MacOS/fyluro` CLI binary separately without sandbox entitlements so Terminal runs keep working.
- Persist the destination folder as a security-scoped bookmark in `UserDefaults`, stay idle on launch (no `/Volumes` auto-scan), and reject single-file drops.
- Do not migrate unsandboxed `CameraCatalog.json` or `UserDefaults` into the sandbox container.

## Consequences

- Strengthens `I-1` and `I-9` at the OS boundary while keeping the CLI usable.
- Ad-hoc signing pins bookmarks to the build's `cdhash`, so users must re-select the destination folder once after an app update.
- `Fyluro.app` and the `fyluro` CLI no longer share `CameraCatalog.json`.
- Revisit if the maintainer obtains a Developer ID certificate or users report high friction after updates.
