# PHOTO

A native macOS photo manager for Apple Silicon. PHOTO indexes originals
**in place** on your drives (including external SSDs), keeps a portable
SQLite catalog, writes metadata to XMP sidecars / embedded XMP without ever
silently overwriting an original, and never full-decodes RAW files while
browsing.

- **Offline-first.** No accounts, no cloud, no subscriptions, no AI features.
- **Originals are sacred.** Metadata writes are atomic (backup → temp →
  verify → replace). Ingest copies are SHA-256 verified before indexing.
  Relinking across moved/renamed volumes is evidence-scored and confirmed
  by you — never guessed.
- **Browse ≠ Refine.** Browsing reads embedded previews through ImageIO
  (zero full RAW decodes, asserted in tests). Full decoding happens only
  in Refine, where the OS `CIRAWFilter` (RAW 9 on current macOS) renders
  the adjustment stack.
- **Verified exports.** JPEG exports search quality against a hard floor
  and a byte cap, embed XMP, carry the source EXIF segment (with pixel
  dimensions patched to the delivered size), and are re-read from disk to
  verify what was written. If the cap can't be met at the floor quality,
  PHOTO says so instead of lying.

## What's new in 1.1

- **Persistent preview cache.** Embedded previews are cached on disk
  (configurable directory/size, manual clear) and served even with the
  SSD disconnected; a changed source file never serves a stale preview.
  The cache is an accelerator only — originals remain the only copies.
- **Volume auto-recognition.** Reconnected SSDs are recognised by
  filesystem UUID / PHOTO marker file at launch; moves and renames are
  reported, unmounted volumes flag offline cleanly, and the catalog
  stays fully usable with drives disconnected.
- **Batch culling.** Right-click thumbnails to build a batch and apply
  stars/flags/labels to all of it at once. Offline photos are updated
  in the catalog immediately and their files are written when the
  volume reconnects — queued writes are never lost.
- **Delivery exports.** New 5 MB / 10 MB / 20 MB presets, filename
  templates (`{name}`, `{seq}`, `{date}`, `{ext}`), a remembered export
  folder, and live progress with cancellation.
- **Metadata integrity suite.** Automated round-trip tests prove
  read → modify one field → write → re-read preserves unrelated
  EXIF/IPTC/GPS/XMP data, including unknown fields from other tools
  (JPEG and RAW sidecars independently).
- **Benchmarks.** Ingest, thumbnail, catalog-reopen and export timings
  run in CI as regression budgets (`docs/14-v11-benchmarks.md`).

## Workflow

| Section | What it does |
|---|---|
| 01 Ingest | Scan a folder in place, or copy-ingest from a card with SHA-256 verification. Volumes are registered automatically. |
| 02 Browse | Contact sheet of embedded previews with search (filename, camera make/model). |
| 03 Cull | Stars, pick/reject flags and colour labels. Picks live in the catalog (XMP has no pick flag — same as Lightroom); stars/reject/labels round-trip through XMP. |
| 03.1 Refine | Full-decode adjustments: exposure, white balance, tone, sharpness and noise reduction, rendered by `CIRAWFilter`. Stored in the catalog per photo. |
| 04 Metadata | Caption, headline, creator, copyright, keywords (flat + hierarchical), GPS. Unknown XMP fields and unknown colour labels from other tools are preserved verbatim. |
| 05 Export & Delivery | Preset-driven verified JPEG export (size cap, quality floor, dimensions). |
| Settings | Catalog backup/integrity check, camera-body registry, RAW resource packs (ICC/DCP/JSON/XMP/TXT ≤ 50 MB, licence + subject required, SHA-256 recorded), diagnostics. |

## Requirements

- macOS 15 or later, Apple Silicon (the v1.0.0 build is arm64).
- The DMG is ad-hoc signed (no Developer ID yet): on first launch,
  right-click the app and choose **Open** to get past Gatekeeper.

## Build from source

Requires Xcode 16.4+ (Swift 6) and a stable Rust toolchain
(`rustup default stable`). The Rust component is a small dependency-free
static library behind a benchmark gate; the app falls back cleanly if it
is absent.

```sh
cargo test --manifest-path Rust/photocore/Cargo.toml
xcodebuild build-for-testing -project PHOTO.xcodeproj -scheme PHOTO \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/dd
scripts/package-dmg.sh            # Release app + DMG in build/package/
```

CI (GitHub Actions, `macos-15`) runs the Rust tests, the full Swift test
suite, a launch screenshot smoke test, and DMG packaging on every push.
Pushing a `v*` tag builds again and publishes a GitHub Release with the
DMG attached.

## Architecture in one paragraph

Swift 6 + SwiftUI/AppKit. A single actor-owned SQLite catalog (WAL,
`synchronous=FULL`, FTS5) stores volumes (tiered identity: filesystem UUID,
volume marker file, name), folders, assets (scan-in-place fingerprints),
metadata cache, sidecars, adjustments, relink candidates and export
presets. MetadataService performs DOM-level XMP surgery that preserves
unknown namespaces/fields, plus byte-level JPEG APP1/EXIF handling.
RelinkScorer combines identity/path/size/timestamp/fingerprint evidence
(filename alone is never sufficient; SHA-256 is decisive). See `docs/`
for the approved architecture package, risk register, schema and
milestone criteria.

## Status

v1.0.0 — see `docs/12-v1-status.md` for the milestone evidence table and
honest limitations (LibRaw adapter gated/deferred behind the Apple RAW
engine, EXIF carry-over for JPEG sources, extended-XMP refusal on
rewrite).

## Licence

MIT — see `LICENSE`. Third-party dependency licences were reviewed during
design; see `docs/08-dependencies-and-licences.md`.
