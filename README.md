<div align="center">
  <img src="docs/assets/logo.svg" width="96" height="96" alt="PHOTO logo">
  <h1>PHOTO</h1>
  <p><strong>A native macOS photo manager that treats your originals as sacred.</strong></p>
  <p>
    <a href="https://github.com/Ennouriii/PHOTO/actions/workflows/build.yml"><img src="https://github.com/Ennouriii/PHOTO/actions/workflows/build.yml/badge.svg" alt="CI"></a>
    <a href="https://github.com/Ennouriii/PHOTO/releases"><img src="https://img.shields.io/github/v/release/Ennouriii/PHOTO" alt="Latest release"></a>
    <a href="LICENSE"><img src="https://img.shields.io/github/license/Ennouriii/PHOTO" alt="License: MIT"></a>
    <img src="https://img.shields.io/badge/macOS-15%2B-2f80ed" alt="macOS 15+">
    <img src="https://img.shields.io/badge/Swift-6-f05138" alt="Swift 6">
    <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-555555" alt="Apple Silicon arm64">
  </p>
</div>

PHOTO indexes originals **in place** on your drives — including external SSDs —
keeps a portable SQLite catalog, writes metadata to XMP sidecars / embedded XMP
without ever silently overwriting an original, and never full-decodes RAW files
while browsing.

<div align="center">
  <img src="docs/screenshots/browse.png" alt="PHOTO Browse — contact sheet of embedded previews" width="860">
</div>

## Why PHOTO

- **Offline-first.** No accounts, no cloud, no subscriptions, no AI features.
- **Originals are sacred.** Metadata writes are atomic (backup → temp → verify →
  replace). Ingest copies are SHA-256 verified before indexing. Relinking across
  moved/renamed volumes is evidence-scored and confirmed by you — never guessed.
- **Browse ≠ Refine.** Browsing reads embedded previews through ImageIO (zero
  full RAW decodes, asserted in tests). Full decoding happens only in Refine,
  where the OS `CIRAWFilter` renders the adjustment stack.
- **Verified exports.** JPEG exports search quality against a hard floor and a
  byte cap, embed XMP, carry the source EXIF segment (pixel dimensions patched
  to the delivered size), and are re-read from disk to verify what was written.
  If the cap can't be met at the floor quality, PHOTO says so instead of lying.

## Features

| | |
|---|---|
| **In-place indexing** | Scan folders where they live — internal drive or external SSD. Nothing is copied unless you ask. |
| **Portable catalog** | One SQLite file (WAL, `synchronous=FULL`, FTS5) travels with your library and works fully offline. |
| **Persistent preview cache** | Embedded previews cached on disk; served with the SSD disconnected, never stale, never a substitute for originals. |
| **Volume auto-recognition** | SSDs are recognised by filesystem UUID / marker file after moves and renames; offline volumes flag cleanly. |
| **Metadata integrity** | DOM-level XMP surgery preserves unknown namespaces and fields; EXIF/IPTC/GPS round-trip intact. Automated round-trip tests per format. |
| **Batch culling** | Stars, pick/reject and colour labels for a whole selection at once — queued in the catalog offline, written to originals on reconnect. |
| **Verified delivery** | Size-capped JPEGs (5/10/20 MB presets), filename templates, progress + cancellation, honest failure reporting. |
| **Tiny footprint** | Native SwiftUI/AppKit, system SQLite, a ~1.7 MB DMG. No Electron, no cloud, no telemetry. |

<div align="center">
  <img src="docs/screenshots/cull.png" alt="Cull — batch rating and flags" width="430">
  <img src="docs/screenshots/export.png" alt="Export &amp; Delivery — presets and templates" width="430">
</div>

## Quick start

**Download (easiest):** grab the latest `PHOTO-<version>-arm64.dmg` from
[Releases](https://github.com/Ennouriii/PHOTO/releases), open it, and drag
`PHOTO.app` to Applications. The DMG is ad-hoc signed (no Developer ID yet): on
first launch, **right-click the app and choose Open** to get past Gatekeeper.

**Build from source:**

```sh
git clone https://github.com/Ennouriii/PHOTO.git
cd PHOTO
xcodebuild build-for-testing -project PHOTO.xcodeproj -scheme PHOTO \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/dd
scripts/package-dmg.sh            # Release app + DMG in build/package/
```

Requires macOS 15+ · Xcode 16.4+ (Swift 6) · a stable Rust toolchain
(`rustup default stable`). The Rust component is a small dependency-free static
library behind a benchmark gate; the app falls back cleanly if it is absent.

## Workflow

| Section | What it does |
|---|---|
| 01 Import | Lightroom-style three-step import (Source → Destination → Review): pick the card itself as the source, choose a destination SSD folder (remembered, changeable mid-review), review/select thumbnail previews, then copy with SHA-256 verification. Add-in-Place mode indexes files where they are. |
| 02 Browse | Keyboard-first contact sheet of embedded previews: arrows move, Space opens the loupe in Fit (whole frame; double-click toggles actual 100%, ⌘0 refits), X batches, Shift+click ranges. Search by filename/make/model. |
| 03 Cull | Instant keyboard rating (Shift+1–5, Shift+0 clears), P/R pick/reject, 2560 px loupe. Picks live in the catalog (XMP has no pick flag — same as Lightroom); stars/reject/labels round-trip through XMP. Full shortcut map under Help → Keyboard Shortcuts. |
| 03.1 Refine | Live adjustments (White Balance → Light → Colour → Detail → Geometry) rendered by `CIRAWFilter`/Core Image at preview size while dragging and at full size on export; interactive crop/straighten overlay. Stored in the catalog per photo. |
| 04 Metadata | Caption, headline, creator, copyright, keywords (flat + hierarchical), GPS. Unknown XMP fields and unknown colour labels from other tools are preserved verbatim. |
| 05 Export & Delivery | Preset-driven verified JPEG export (size caps, quality floors, dimensions, filename templates) including **Full size — JPEG 100%**; progress and cancellation. |
| Settings | Preview-cache controls, catalog backup/integrity check, camera-body registry, RAW resource packs (ICC/DCP/JSON/XMP/TXT ≤ 50 MB, licence + subject required, SHA-256 recorded), diagnostics. |

## In development (next minor)

- **Keyboard-first Browse/Cull.** Arrow navigation, Space loupe at
  1600/2560 px from embedded previews, split focus/batch selection
  (⌘-click, Shift-range, X), and immediate Shift+1–5 ratings / P/R
  flags through the offline-safe queued-write path. See
  [`docs/19-v13-keyboard-workflow.md`](docs/19-v13-keyboard-workflow.md)
  for the audit, root causes and remaining Refine/IPTC phases.

## What's new in 1.4

- **Refine feels live.** Previews decode at preview size (scaled CIRAW /
  ImageIO thumbnail) and cache the decode, renders are serialized behind a
  40 ms debounce with a fast 1024 px pass + settled 1600 px pass — no more
  full-sensor render per slider tick.
- **Real crop tool.** Lightroom-style overlay: drag the rectangle or its
  handles, thirds grid, angle drag handle, aspect presets
  (Original/1:1/4:5/3:2/16:9), straighten ±45°. Straightening alone never
  crops the frame.
- **Loupe modes.** Fit / 100% / Fill with an honest percentage;
  double-click toggles Fit ⇄ actual pixels at full embedded-preview
  resolution.
- **Clearer import** (numbered Source/Destination/Review panels, review
  sidebar) and **Lightroom-ordered metadata** fields.
- **Full size — JPEG 100%** export preset.

## What's new in 1.2

- **Lightroom-style import.** Pick the card itself as the source — no folder
  drilling — choose a destination once (remembered, with recents), then review
  and select photos in Browse before anything is copied. Copies are SHA-256
  verified; duplicates are detected and never overwritten.
- **Catalog manager.** Create and switch between catalogs (`.photo` packages)
  from Settings — one catalog per assignment, client or trip.
- **New app icon** and consistent module icons across the sidebar.

See [`docs/18-v12-import.md`](docs/18-v12-import.md).

## What's new in 1.1

- **Persistent preview cache** — configurable directory/size, manual clear,
  offline hits, stale-proof keys. The cache is an accelerator only; originals
  remain the only copies.
- **Volume auto-recognition** — reconnected SSDs are identified at launch;
  moves and renames are reported instead of silently breaking paths.
- **Batch culling** — apply ratings/flags/labels to a whole selection; offline
  writes queue in the catalog and flush automatically on reconnect.
- **Delivery upgrades** — 5/10/20 MB presets, `{name}{seq}{date}{ext}` filename
  templates, remembered destination, progress + cancellation.
- **Metadata round-trip suite** — proves one-field edits preserve everything
  else (JPEG and RAW sidecars independently).
- **Benchmarks & hardening** — CI performance budgets, hardened runtime,
  LibRaw evaluation with an explicit adoption gate. Details:
  [`docs/17-v11-status.md`](docs/17-v11-status.md).

## Architecture

Swift 6 + SwiftUI/AppKit. A single actor-owned SQLite catalog stores volumes
(tiered identity: filesystem UUID, volume marker file, name), folders, assets
(scan-in-place fingerprints), metadata cache, sidecars, adjustments, relink
candidates and export presets. `MetadataService` performs DOM-level XMP
surgery that preserves unknown namespaces/fields, plus byte-level JPEG
APP1/EXIF handling. `RelinkScorer` combines identity/path/size/timestamp/
fingerprint evidence (filename alone is never sufficient; SHA-256 is decisive).
Browse renders embedded previews only; Refine is the single full-decode path.

Start with [`docs/README.md`](docs/README.md) — risk register, schema,
milestone criteria and the full decision history.

## Documentation

| Doc | Subject |
|---|---|
| [`docs/12-v1-status.md`](docs/12-v1-status.md) | v1.0.0 milestone evidence and honest limitations |
| [`docs/14-v11-benchmarks.md`](docs/14-v11-benchmarks.md) | Performance budgets and measured CI figures |
| [`docs/15-libraw-evaluation.md`](docs/15-libraw-evaluation.md) | LibRaw vs Apple RAW engine: licensing, RAF coverage, adoption gate |
| [`docs/16-distribution.md`](docs/16-distribution.md) | Hardened runtime, Developer ID and notarization runbook |
| [`docs/17-v11-status.md`](docs/17-v11-status.md) | v1.1 status vs. the original directive, milestone by milestone |

## Development

```sh
cargo test --manifest-path Rust/photocore/Cargo.toml   # Rust bridge tests
xcodebuild test -project PHOTO.xcodeproj -scheme PHOTO \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/dd
```

CI (GitHub Actions, `macos-15` arm64) runs the Rust tests, the full Swift suite
(55 tests), a launch screenshot smoke test, section screenshots, and DMG
packaging on every push. Pushing a `v*` tag builds again and publishes a GitHub
Release with the DMG attached.

Section screenshots in this README are refreshed automatically by
`.github/workflows/screenshots.yml`. Contributions are welcome — see
[`CONTRIBUTING.md`](CONTRIBUTING.md). Security reports:
[`SECURITY.md`](SECURITY.md).

## Status

v1.4.0 — see `docs/19-v13-keyboard-workflow.md` (v1.3 roadmap + v1.4 UX addendum) and `docs/18-v12-import.md` for per-milestone evidence and the honest
limitations carried forward (LibRaw adapter gated/deferred behind the Apple RAW
engine, EXIF carry-over for JPEG sources, extended-XMP refusal on rewrite,
ad-hoc signing pending Developer ID enrolment).

## Licence

MIT — see [`LICENSE`](LICENSE). Third-party dependency licences were reviewed
during design; see [`docs/08-dependencies-and-licences.md`](docs/08-dependencies-and-licences.md).
