# 07 — Export & Maximum JPEG File Size

## 1. Algorithm (decision D-EXP-1)

```
encode(quality = start) → measure bytes
if bytes ≤ maxBytes: done (verify file on disk)
else binary-search quality in [floor, start]:
    while range > ε: mid → encode → compare → narrow
if even floor-quality encode > maxBytes:
    FAIL HONESTLY → choices: reduce dimensions (scale in 0.9 steps,
    re-run search, min dimension guard) or relax limit or accept floor file
    exported as-is with the oversize clearly reported — never claimed compliant
final: re-open written file, assert byteSize ≤ maxBytes (when claimed) and
       assert it decodes; record bytes/quality/dimensions in export report
```

- Encodes go to in-memory `Data` during the search; only the final candidate
  hits disk. Size is monotonic-ish in quality for a fixed encoder/settings;
  the search is therefore bounded (≈⌈log₂ steps⌉ encodes, typically ≤7 with
  ImageIO's 0.01-step quality factor).
- Encoder: ImageIO JPEG destination (quality factor 0.05–1.0 usable range,
  embedded colour profile honoured). If M6 measurement shows its granularity
  cannot land within 2% of typical agency caps (e.g. 500 KB/1 MB) efficiently,
  the libjpeg-turbo candidate (doc 08) is evaluated behind the same interface.

## 2. Quality floor (protect the photograph)

- Default floor **0.70** (preset-configurable in `export_presets.quality_floor`),
  hard user-adjustable range 0.50–0.95 with a warning below 0.60.
- The floor is never crossed silently to satisfy a byte cap. Failure UX states:
  requested limit, smallest achievable size at the floor, and the three options
  above. This is a delivery requirement, not permission to destroy quality.

## 3. Rules carried into ExportService

- Export only online, present originals; offline assets are listed as blocked
  with volume names (never skipped silently).
- PNG is not a normal export option; DNG conversion is an advanced option
  explicitly **out of v1 scope** (its SDK/licence and colour-pipeline cost are
  a separate decision; RAW passthrough-copy remains available).
- Metadata policy per preset: embed (default) / strip-unshared; exported files
  are verified (size, decode, key metadata present) before the success report.
- Property tests (M6): for every corpus image × cap combination, if the app
  reports success then `outputBytes ≤ cap` — zero exceptions.
