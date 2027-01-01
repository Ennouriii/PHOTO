# PHOTO — Architecture Documentation (Pre-Implementation)

**Status:** Approved by the project owner on 2027-01-01. v1.0.0 shipped the same
day ([12-v1-status.md](12-v1-status.md)); v1.1.0 followed with the preview cache,
volume auto-recognition, batch culling, delivery exports and CI benchmarks
([13-v11-plan.md](13-v11-plan.md), [17-v11-status.md](17-v11-status.md)).
**Date:** 2027-01-01
**Repository:** `Ennouriii/PHOTO` (source of truth)

This folder resolves, *before* large-scale implementation, the architectural
decisions identified in the risk review. Nothing here silently modifies existing
project files. Each document ends with the decisions it asks the project owner
to approve.

| Doc | Subject | Decision needed |
|---|---|---|
| [00-environment-verification.md](00-environment-verification.md) | Actual GitHub-connected macOS environment: versions, capabilities, limits | Accept CI-based macOS development loop |
| [01-risk-assessment.md](01-risk-assessment.md) | Risk register with severity, mitigation, verification | Accept mitigations & gates |
| [02-architecture-overview.md](02-architecture-overview.md) | Modules, Swift 6 / Rust boundary, data flow | Approve module map & Rust gate |
| [03-catalog-database-and-storage.md](03-catalog-database-and-storage.md) | SQLite schema, cache layout, external-SSD strategy (+ [`schema/catalog-v1.sql`](schema/catalog-v1.sql)) | Approve v1 schema |
| [04-raw-pipelines.md](04-raw-pipelines.md) | Separate Browse vs Refine pipelines; Fujifilm RAF; LibRaw vs Apple RAW | Approve hybrid strategy + M2 head-to-head gate |
| [05-metadata-sidecar-and-colour-labels.md](05-metadata-sidecar-and-colour-labels.md) | Metadata preservation, sidecars, XMP rating/label mapping, round-trip tests | Approve mapping & writer strategy |
| [06-external-volumes-and-relinking.md](06-external-volumes-and-relinking.md) | Volume identity, tiered verification, relink scoring | Approve thresholds & ambiguity policy |
| [07-export-max-jpeg-size.md](07-export-max-jpeg-size.md) | Maximum-JPEG-size algorithm with quality floor | Approve floor default & failure UX |
| [08-dependencies-and-licences.md](08-dependencies-and-licences.md) | Library/licence table with ship / oracle / reject verdicts | Approve licence gates |
| [09-camera-support-and-test-fixtures.md](09-camera-support-and-test-fixtures.md) | Settings → Camera Support; fixture separation & manifest | Approve resource-pack policy |
| [10-first-prototype-milestones-and-tests.md](10-first-prototype-milestones-and-tests.md) | First vertical slice; M1–M6 measurable acceptance criteria | Approve prototype scope |
| [11-m1-status.md](11-m1-status.md) | M1 implementation evidence and remaining limitations | Record completion |
| [12-v1-status.md](12-v1-status.md) | v1.0.0 evidence: CI runs, test counts, honest limitations | Record completion |
| [13-v11-plan.md](13-v11-plan.md) | v1.1 plan (V11-M1…M7) with acceptance criteria and execution status | Record completion |
| [14-v11-benchmarks.md](14-v11-benchmarks.md) | CI performance budgets and measured figures | Record results |
| [15-libraw-evaluation.md](15-libraw-evaluation.md) | LibRaw vs Apple RAW engine: licensing, RAF coverage, parity gate | Approve defer decision |
| [16-distribution.md](16-distribution.md) | Hardened runtime, Developer ID + notarization runbook | Record plan |
| [17-v11-status.md](17-v11-status.md) | v1.1 evidence mapped to the original directive (§§1–10) | Record completion |
| [18-v12-import.md](18-v12-import.md) | v1.2 import redesign: catalog packages, card-source review in Browse, remembered destinations | Record completion |
| [19-v13-keyboard-workflow.md](19-v13-keyboard-workflow.md) | Keyboard-first Browse/Cull audit and phased correction plan (P0–P4 status) | Record completion |
| [20-iptc-metadata.md](20-iptc-metadata.md) | IPTC Core+Extension field mapping, catalog schema v2, batch/modified semantics | Record completion |
| [index.html](index.html) | GitHub Pages landing page (this folder is the Pages source) | — |

## Non-negotiable principles (in priority order)

1. Data integrity — originals are never modified accidentally or silently. [01](01-risk-assessment.md)
2. Metadata integrity — unknown EXIF/IPTC/XMP is preserved, never dropped.
3. RAW compatibility — Browse never full-decodes; Refine renders predictably.
4. External-SSD reliability — catalog works fully offline; relinking never guesses.
5. Browsing/ingestion performance — measured, not assumed.
6. Editing/export correctness — verified output, honest failure reporting.
7. App size / resource efficiency.
8. Interface refinement.

## Scope guardrails carried into every decision

Native macOS, Apple Silicon (M1 baseline), Swift 6 + SwiftUI/AppKit.
No Tauri/Electron/web UI. Offline-first; no accounts, cloud, or subscriptions.
Originals stay in their folders on external SSDs; one central SQLite catalog.
Out of scope: full RAW studio, HSL/curves/layers/retouching/generative or AI
features, masking, video, social/cloud delivery, complex DAM, gallery publishing.
