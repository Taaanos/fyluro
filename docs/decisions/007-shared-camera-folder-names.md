# ADR-007: Allow Multiple Camera Codes to Share One Library Folder Name

- **Date:** 2026-10-05
- **Status:** Accepted
- **Area:** Camera Catalog / Library
- **Affects:** `Fyluro.app`, `ROL-6` Section 6

## Context

One physical camera can write different model codes across apps (for example, `Apple iPhone 15 Pro 13mm` vs `iPhone 15 Pro`). The camera catalog matches exact normalized model codes.

## Decision

- Allow multiple camera codes in the user camera catalog to map to the same display name and library folder.
- Show an informational `"Same folder as …"` note in the UI without blocking the save.

## Consequences

- Users can group files from different model strings of the same camera into one library folder.
- Multiple codes pointing to one folder is intentional and never treated as a conflict error.
