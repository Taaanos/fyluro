# ADR-006: Keep macOS 13 as Minimum Deployment Target

- **Date:** 2026-10-04
- **Status:** Accepted
- **Area:** UI / Platform
- **Affects:** `Package.swift`, `Fyluro.app`, `docs/archive/stories/ui-overhaul/`

## Context

During the UI overhaul, we considered raising the minimum macOS version above macOS 13 to use newer SwiftUI surface APIs such as Liquid Glass (`.glassEffect`). However, the overhaul is mostly structural (route panel, Form sheets, stat grid, action bar), which works on macOS 13.

## Decision

- Keep macOS 13 as the minimum deployment target so older Macs stay supported.
- Place any macOS-version-specific `#available` material checks inside the shared `Surface` component with a macOS 13 fallback.

## Consequences

- Older Macs remain supported during and after the UI overhaul.
- Raising the minimum OS later is cheap (remove one fallback branch), whereas lowering it later is hard.
