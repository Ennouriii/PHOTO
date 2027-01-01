# 04 — RAW Pipelines: Browse vs Refine (Fujifilm RAF Focus)

## 1. Two pipelines, hard boundary

### Browse / contact sheet (throughput path)

```
File → CGImageSource (ImageIO)
     ├─ embedded JPEG preview / RAW thumbnail   (kCGImageSourceCreateThumbnailFromImageAlways)
     ├─ fast metadata dictionaries (EXIF/IPTC)     (kCGImageSourceCopyMetadataAtIndex)
     └─ sidecar XMP read (own fields only, unknowns untouched)
→ thumbnail/preview cache → contact sheet
```
**Rule: Browse never full-decodes RAW sensor data.** Acceptance test asserts
zero full decodes during a 5,000-image browse (doc 10, M5).

### Refine (correctness path — only when a photo is opened for adjustment)

```
RAF → RAW unpack (CFA + black level + white balance multipliers)
    → demosaic (X-Trans pattern for Fujifilm) → colour matrix/profile → working space
    → exposure / highlight recovery / tone → non-destructive adjustments (stored JSON)
    → render on export; original RAF never modified
```

## 2. Candidate Refine engines

| | Apple `CIRAWFilter` (Core Image) | LibRaw (adapter we own) |
|---|---|---|
| Availability | macOS 15 SDK today; `supportedDecoderVersions` / `supportedCameraModels` introspected per file/OS | Vendored/brew in CI today; not preinstalled on runner — build step added at M2 |
| Fujifilm RAF | Apple supports X-H2S (X-Trans 5 HS) and X-T2 (X-Trans III) including compressed variants in current OS releases; verify per-fixture on the pinned OS | RAF lossless compression supported since 2016 (adaptive differential codec over vertical stripes); X-H2S listed in current LibRaw changelogs (incl. pre-1.03 firmware metadata quirk) |
| Colour control | Calibrated properties only (exposure, WB temp/tint, sharpness, noise reduction…); Apple's colour science, opaque | Full control — and full responsibility: we must implement demosaic choice, colour matrix, tone curve; LibRaw's own dcraw-inherited conversion is explicitly *not* production-quality per its docs |
| Consistency | Can shift across OS releases (new pipeline versions; opt-in stays pinned per adjustments version) | Deterministic across OS versions given same versions of our pipeline |
| Licence | Apple platform terms | LGPL-2.1-or-CDDL-1.0 dual (doc 08); GPL demosaic packs banned |
| Performance | GPU/ANE-accelerated, tiled rendering designed for interactive edits | CPU (parallelisable by stripe); must be benchmarked |

**Recommendation (decision D-RAW-1): hybrid, gated at M2.**
Refine v1 defaults to `CIRAWFilter` (native, zero licence surface, best
interactive performance). In parallel, M2 builds a LibRaw adapter behind the
same `RawRenderingEngine` protocol and runs a head-to-head on real fixtures.
LibRaw becomes default only if measurements show Apple rendering diverging
unacceptably (or lossy-RAF gaps appear) *and* our own colour pipeline passes
the same tests. The protocol keeps both engines shippable per-camera, with
the engine recorded in `adjustments.engine`.

## 3. Fujifilm variants that must be in the fixture matrix

| Body | Sensor | Bit depth | RAF variants to test |
|---|---|---|---|
| X-H2S | X-Trans 5 HS, 26.16 MP stacked | 14-bit | Uncompressed · Lossless compressed · Lossy compressed ("Compressed") |
| X-T2 | X-Trans III, 24.3 MP | 14-bit | Uncompressed · Lossless compressed |

Lossy-compressed RAF is the known divergence point across decoders
(some open-source decoders report it unsupported/preview-only while Apple's
decoder handles it) — hence per-variant support states, never silent fallback:
`full-decode` / `preview-only (unsupported variant)` with the reason shown.

## 4. Browse-preview vs Refine-render consistency

The embedded JPEG *is* the camera's rendering (Film Simulation, in-camera
tone curve); a neutral RAW render *should* differ somewhat. To keep that
difference predictable rather than alarming:

1. Refine starts from **camera white balance** (`AsShotNeutral`/EXIF WB), so
   initial exposure/WB are close; remaining delta is tone/colour rendering.
2. `03.1 Refine` opens with an A/B: **Camera preview** vs **Current render**,
   toggleable (key `\\`), labelled as such.
3. Both paths colour-manage to the display profile; Browse uses the embedded
   ICC profile to sRGB working space — no double conversion.
4. M2 measures per-fixture ΔE2000 on colour-checker + skin + neutral patches
   (camera JPEG vs each engine) and publishes mean/p95 in CI. Acceptance:
   engine-vs-camera deviation documented; *engine-vs-engine* (Apple vs LibRaw)
   deviation within agreed tolerance or the difference is a documented,
   user-visible engine choice — never an accident.

## 5. Non-destructive guarantee

Adjustments live in `adjustments.settings_json` (engine + schema version).
Export renders from original + adjustments. RAF files are opened read-only;
a hashing test proves bytes-before == bytes-after across a full Refine session.
