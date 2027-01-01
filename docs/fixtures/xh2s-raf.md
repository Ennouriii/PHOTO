# Fujifilm X-H2S RAF fixtures (owner samples — never committed)

*P4 gate evidence for decision D-RAW-1 (`docs/15`). These three files are
the owner's photographs. They live **outside Git** in `PHOTO-fixtures/`
(git-ignored) or `$PHOTO_FIXTURES_DIR`; only their hashes and structural
facts are recorded here.*

## The samples

| File | Bytes | MD5 (Drive `md5Checksum`) | SHA-256 |
|---|---|---|---|
| DSCF6374.RAF | 25,005,648 | `cfdd123b2eea9415470cca3c2c2c17dd` | `d3b768b65e4dd2bbef9c32962dd41d3f683d5d2703998cb09c99f89e55db640d` |
| DSCF6375.RAF | 24,844,320 | `4a3933920413a2b8feb8bf1e6888a2e4` | `ae938401a12f7910cde84d6100411d44f61e53c59b5c6aeb9dc343d98becfd2a` |
| DSCF6376.RAF | 25,212,192 | `df5a4e39d96608c2c8d03f39200dde24` | `d94a2144d255fecbcf815cc17174befcbbcf21cd24f9467442605caec6c67763` |

Intake (2027‑01‑01): downloaded from the owner's Google Drive via the
connector staging path, MD5s matched Drive's recorded checksums exactly,
then moved to `PHOTO-fixtures/`. Originals in Drive were never modified.

## Structural facts (reproduce with `python3 scripts/probe-raf.py`)

All three files are near-identical sequential frames (same second):

- RAF container: signature `FUJIFILMCCD-RAW `, container version `0201`,
  camera model string at offset 28.
- Body: **FUJIFILM X-H2S**, firmware `Digital Camera X-H2S Ver7.30`.
- Lens: **XF16-55mmF2.8 R LM WR** at 16 mm.
- Exposure: 1/250 s, f/4.5, ISO 500 (EXIF `ExposureTime`, `FNumber`,
  `ISOSpeedRatings` all parse cleanly).
- Orientation 1 (landscape) in all three.
- **Embedded preview**: a full JPEG at offset 148, 4416×2944 px
  (~13 MP, 3.42–3.55 MB), carrying the EXIF APP1 (`Make`, `Model`,
  `Software`, `DateTime`, lens tags, `PixelX/YDimension` = 4416×2944).
- **EXIF thumbnail**: 160×120 JPEG inside the preview's IFD1.
- Drive's own parsed metadata reports the full raw frame as 6264×4176.

## What this proves for the gate

1. **Browse/Cull path (embedded previews only) is fully provisioned.**
   The 4416×2944 embedded JPEG means `BrowsePipeline.embeddedPreview`
   can serve thumb256/512 and preview1600/2560 without ever decoding
   the sensor data. The fixture-gated tests assert exactly this with
   `DecodeCounter` staying at zero.
2. **EXIF is readable through ImageIO's TIFF/EXIF dictionaries** (the
   probe's independent parser reads Make/Model/exposure/lens; the
   gated tests assert the same through `BrowsePipeline.readImageMetadata`).
3. **Full decode is the remaining macOS-side evidence.** Sensor decode
   (CIRAWFilter vs LibRaw) can only be measured where a Mac with these
   files exists — the owner's machine. The fixture-gated tests in
   `PHOTOTests` (`testRealXHSRAF...`) run there automatically when the
   files are present and skip cleanly everywhere else (CI has no
   fixtures and never will: photographs are not committed).
4. Files are ~25 MB for a 26 MP frame ⇒ **lossless-compressed RAF**
   (the variant LibRaw has supported since 2016 and Apple supports
   natively — `docs/15`). No lossy-compressed RAF sample exists in this
   corpus yet; that variant remains the known LibRaw blind spot and is
   the strongest argument for keeping Apple as the primary engine.

## How to run the gate locally

```sh
python3 scripts/probe-raf.py            # structural evidence, anywhere
# then, on the Mac with the fixtures in PHOTO-fixtures/:
xcodebuild test -scheme PHOTO -destination 'platform=macOS' \
  -only-testing:PHOTOTests/testRealXHSRAFEmbeddedPreviewsAndMetadata \
  -only-testing:PHOTOTests/testRealXHSRAFRefineDecodeAndSidecar
```

`PHOTO_FIXTURES_DIR` overrides the fixture directory. If a gated test
fails, it fails loudly with the file path — it never silently passes on
an absent corpus beyond the explicit skip.
