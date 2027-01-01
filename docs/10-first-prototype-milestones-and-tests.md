# 10 — First Working Prototype, Milestones & Measurable Tests

## 1. First working prototype (vertical slice, P0)

Not the whole app — one honest end-to-end thread proving the risky seams:

1. App launches (Xcode project generated in-repo; SwiftUI shell, AppKit contact sheet stub).
2. **Ingest** one folder → SQLite catalog created from `catalog-v1.sql` → assets indexed, volumes recorded.
3. **Browse** contact sheet using embedded previews only; offline badge logic stubbed via temp volume.
4. **Cull** rate (1–5/reject), colour label (six colours + unknown preserved), flag — persisted to catalog *and* XMP sidecar.
5. **Export** one JPEG ≤ a preset byte cap via the doc-07 search, with verified report.
6. Rust smoke: `photocore-rs` staticlib linked, one batch-hash function called from Swift, benchmark printed to CI summary.

Explicitly *not* in P0: Refine rendering (single-image `CIRAWFilter` preview placeholder), relink UI, camera-support downloads. Exit = the thread runs green in CI with tests below; UI polish is not a P0 criterion.

## 2. Milestones & acceptance criteria

| MS | Scope | Measurable exit criteria |
|---|---|---|
| **M1 Environment & architecture** | Xcode project, CI build/test pipeline, Rust staticlib smoke link, module skeletons | CI green on `macos-15`: `xcodebuild build-for-testing` + unit tests + Rust `cargo test`; versions pinned & reported via step summary; headless launch screenshot artifact produced |
| **M2 RAW compatibility** | Browse extraction; Refine engine head-to-head (Apple vs LibRaw adapter) on X-H2S/X-T2 matrix | Fixtures fetched by checksum; embedded-JPEG extraction 100% on corpus; full decode 100% uncompressed+lossless (lossy state per matrix, never wrong pixels); per-fixture ΔE/wb report published; engine decision recorded (D-RAW-1) |
| **M3 Catalog & storage** | Schema migrations, ingest scan/copy-verify, volume identity, relink engine + UI model | 10k-file synthetic tree scan/index benchmark published; relink scenario suite (doc 06 §3) passes; corrupt-catalog restore + rescan-rebuild drills pass |
| **M4 Metadata** | Read/index; surgical sidecar writer; embedded-write gate (doc 05 §3) | Round-trip corpus: caption/keywords/copyright/creator/headline edits diff-clean except intended fields; unknown-namespace survival 100%; rollback drill passes; label/rating fixtures (§6 doc 05) pass |
| **M5 Performance** | Contact-sheet perf, thumbnail pipeline, Rust gate decisions, cache eviction | 5,000-image browse with **zero** full RAW decodes; scroll smoothness + memory envelope recorded on M1-class hardware (CI numbers + local script); each Rust module kept/killed by the ≥15%/2× gate with published numbers |
| **M6 Editing & delivery** | Refine adjustments (non-destructive), export presets, max-size search, metadata embed/verify | Property test: claimed-success ⇒ bytes ≤ cap (0 violations); floor-violation UX paths covered; exported metadata verified against source fields; RAF bytes-before==after hash test passes |

## 3. Test layers

- **Unit** (Swift Testing/XCTest + `cargo test`): schema migrations, scoring,
  label mapping, size-search over encoded fixtures, XML sidecar surgery.
- **Integration** (headless CI): temp-volume ingest/relink scenarios,
  sidecar round-trips with ExifTool oracle dumps, catalog backup/restore.
- **UI smoke** (headless `open -n` + `screencapture`, SawTone-proven pattern):
  launch, ingest fixture folder, screenshot + accessibility snapshot asserted.
- **Manual hardware checklist** (owner's Mac, recorded in-repo): real SSD
  disconnect/reconnect, X-H2S/X-T2 cards, Lightroom/Photo Mechanic label
  round-trip, 500 KB agency-cap export. CI cannot fake these — they are named
  exit items, not footnotes.

## 4. Benchmark discipline

Benchmarks are CI step-summary reports over fixed synthetic corpora
(10k small files; 5k-preview contact sheet; encode-size sweeps), never
single-run anecdotes. A benchmark that regresses >10% fails M5/M6 gates.
All numbers cite hardware (runner arm64 macOS 15.8.3 today; owner's M1 for
the local script) because absolute values without context are decoration.
