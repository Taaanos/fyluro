# ADR-002: Camera Labels Are an Experimental App Setting

- **Date:** 2026-10-05
- **Status:** Accepted
- **Area:** Camera Catalog / App
- **Affects:** `Fyluro.app`, `IngestRequest.swift`, `ROL-6` Section 6
- **Legacy ID:** ADR 0002

## Context

A camera label becomes a library folder name. Changing a label later routes new files to a new folder, because Fyluro never renames existing folders (`I-2`). That can split a library. The owner considers camera labels experimental.

## Decision

- Add an app-only setting `"Use camera labels (experimental)"`, off by default.
- Ignore the camera catalog and use raw model codes when the setting is off.
- Snapshot the setting at run start into `IngestRequest` (`I-10`) and record `camera_catalog_used` in the receipt.
- Keep the CLI independent with no setting; the CLI always reads the catalog.

## Consequences

- The app and CLI can produce different folder names for the same card when the app setting is off and a catalog exists.
- The scan preview stays stale after a setting change until the next scan.
- Revisit when the feature leaves experimental status or users report app/CLI folder mismatches.
