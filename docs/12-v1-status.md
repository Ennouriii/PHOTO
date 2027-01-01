# PHOTO v1.0.0 status

Evidence from the `macos-15` GitHub Actions runner (Xcode 16.4, Swift 6.1.2,
macOS 15.8.3 arm64). Every milestone below ran the full build + test suite;
hardware-dependent claims were never faked.

| Milestone | Evidence | Result |
|---|---|---|
| M1 skeleton, Rust ABI bridge | run 53126211397 | success, 5 tests |
| Core services (catalog, ingest, browse, metadata, relink, refine, export) + UI wiring | run 53133946984 | success, 19 tests, 0 failures |
| EXIF carry-over for verified exports | run 53134544692 | success, 20 tests, 0 failures |
| DMG packaging in CI | run 53134748320 | success; `PHOTO-DMG` artifact 1,537,443 bytes; `hdiutil verify` passed |
| Release | tag `v1.0.0` → `PHOTO Release` workflow | DMG attached to the GitHub Release |

## What shipped in v1.0.0

- Portable SQLite catalog (WAL, FULL synchronous, FTS5) indexing originals
  in place; scan-in-place and SHA-256-verified copy-ingest.
- Volume identity (filesystem UUID + `.photo-volume.json` marker + name) and
  evidence-scored relinking (≥90 auto-linkable, 60–89 confirm, <60
  insufficient; filename alone never sufficient).
- Browse pipeline using embedded previews only — a test asserts the
  full-decode counter stays at zero across 40 files.
- Refine pipeline on Apple `CIRAWFilter` with catalog-stored adjustments.
- Metadata service: XMP sidecars for RAW, embedded XMP for JPEG, unknown
  namespaces/fields and unknown colour labels preserved; atomic
  backup→temp→verify→replace writes; pick flags catalog-only by design
  (XMP cannot represent them, matching Lightroom).
- Verified JPEG export: bounded quality search with floor, honest oversize
  failure, XMP embedded, source EXIF APP1 carried over with pixel
  dimensions patched to the delivered size.
- Camera-body registry and gated resource-pack import (≤ 50 MB, licence +
  subject required, SHA-256 recorded).
- Rust `photocore` static library behind the D-REST-1 benchmark gate
  (ABI v1 batch checksum; no hot path taken without benchmark evidence).

## M2 RAW gate outcome (D-RAW-1)

The hybrid design was approved: Apple `CIRAWFilter` by default, LibRaw
adapter behind the same boundary if the head-to-head gate fails. Shipped
v1.0.0 uses the Apple engine exclusively:

- `CameraSupportService.capability(make:model:)` probes the OS-published
  model list when available and otherwise defers to per-file `CIRAWFilter`
  creation at Refine time; Browse works for any RAW via embedded previews.
- `RefineService.rawImage()` is the isolated adapter point where a LibRaw
  implementation would slot in without touching callers.
- No LibRaw binary is vendored in v1.0.0 (licence-reviewed options and the
  GPL-demosaic-pack exclusion are recorded in `docs/08`).

## Known limitations (honest list)

- Ad-hoc signing only: Gatekeeper requires right-click → Open on first
  launch. Developer ID signing + notarization are follow-ups.
- EXIF carry-over applies to JPEG sources. RAW exports embed XMP and the
  rendered pixels; camera EXIF is not synthesized for RAW deliveries.
- Extended XMP (multi-segment) packets are refused on rewrite rather than
  risk corruption.
- Thumbnail previews are memory-cached per session; a persistent preview
  cache (`cache_files` schema exists) is a performance follow-up.
- The Rust component currently proves the ABI/bridge contract; further
  Rust adoption remains gated on ≥15% or ≥2× benchmark wins.
