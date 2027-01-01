# 02 — Architecture Overview & Swift/Rust Boundary

## 1. Style

Native macOS (Apple Silicon, M1 baseline), Swift 6 with strict concurrency,
SwiftUI shell + AppKit where the contact sheet/keyboard/performance demand it.
Modular by subsystem so each hard problem (RAW, metadata, relinking) is
isolated behind a protocol and independently testable. Deployment target for
the prototype: **macOS 15** (matches the verified CI SDK 15.5 / Swift 6.1.2 /
Xcode 16.4 environment); revisiting a macOS 14 floor is an M2 decision once
`CIRAWFilter` version behaviour is measured.

## 2. Modules

```
PHOTO.app
├─ AppShell            SwiftUI windows, menus, Settings (incl. Camera Support)
├─ ContactSheetUI      AppKit collection view, keyboard culling, drag/drop
├─ Catalog             SQLite store (doc 03), GRDB-or-C-API layer, migrations, backups
├─ Ingest              Folder/volume scans, optional copy-ingest + SHA-256 verify
├─ BrowsePipeline      ImageIO embedded previews + fast metadata read (doc 04)
├─ RefinePipeline      RawRenderingEngine protocol ─┬─ AppleCIRAWEngine
│                                                  └─ LibRawEngine (M2 gate)
├─ MetadataService     Read/index/cache; sidecar writer; embedded writer gate (doc 05)
├─ RelinkService       Volume identity, scoring, candidate UI model (doc 06)
├─ ExportService       JPEG render + max-size search + metadata embed (doc 07)
├─ CameraSupport       User bodies, capability probe, resource packs (doc 09)
└─ RustBridge          Narrow C ABI → photocore-rs (staticlib)
        photocore-rs: parallel walk/stat batching, SHA-256/BLAKE3, duplicate
        detection, fingerprint tiers — only what passes the benchmark gate
```

Dependency rules: UI → services → (Catalog | pipelines | RustBridge);
pipelines never talk to each other; only `Catalog` touches SQL; only
`MetadataService` writes sidecars/files; only `ExportService` writes
deliverables. Background work runs on Swift actors with cancellation;
the main actor owns UI state.

## 3. Swift/Rust boundary (decision D-RUST-1)

Swift owns: UI, ImageIO/Core Image, volume detection (DiskArbitration),
dialogs, catalog transactions, all user-facing decisions.
Rust owns *only* measured-hot, embarrassingly parallel byte work.

- Interface: hand-written C ABI (`photocore_*` functions, opaque handles,
  `CFData`/buffer in-out), low call frequency (batch buffers, never per-file
  chatty calls from the hot loop). UniFFI (MPL-2.0) only if the surface outgrows it.
- **Benchmark gate:** a Rust implementation ships only if it beats the Swift/
  Foundation baseline by ≥15% *or* ≥2× on the relevant CI/local benchmark
  (scan+hash throughput on a 10k-file synthetic tree) without exceeding the
  prior memory envelope. Results published in the CI step summary (doc 10).
- No Rust SQLite (Swift owns the catalog), no Rust UI, no duplicated Apple
  functionality. The crate must build with the preinstalled Rust 1.100.1
  `aarch64-apple-darwin` toolchain on the `macos-15` runner (verified, doc 00).

## 4. Runtime data flows

- **Ingest:** pick folder/card → scan (Rust-assisted walk if gated) → stat +
  header read → fingerprint tier-1 → catalog upsert → thumbnail queue.
- **Browse:** catalog query → cache-or-generate ImageIO thumbnails → AppKit sheet.
- **Cull/metadata:** rating/label/flag + fields → catalog immediately;
  sidecar/embedded write debounced per batch, backed-up, verified (doc 05).
- **Refine:** open original via engine protocol → adjustments JSON saved per edit.
- **Export:** only assets whose volume is online and file verified present;
  render → size search → embed metadata → write deliverable → report bytes.
- **Reconnect:** volume events + launch scan → identity match (doc 06) →
  availability refresh; mismatches surface as relink candidates, never edits.
