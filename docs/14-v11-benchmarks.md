# 14 — Performance benchmarks (v1.1 §7)

*Method: profile before optimizing. The benchmark test
(`testBenchmarkIngestThumbnailsReopenExport`) runs in CI on every push
and publishes its timings into the run summary + diagnostics check-run.
Budgets are regression guards, not targets: if a change makes any
operation slower than budget, CI fails and the regression gets
profiled before it ships.*

## What is measured

Synthetic corpus (generated in the test, no photographs involved):
240 × 320×240 JPEGs in one folder, indexed in place.

| Operation | What it covers | Budget (macos-15 CI) |
|---|---|---|
| Ingest scan | directory walk + ImageIO metadata + streaming SHA-256 + SQLite insert, 240 files | < 60 s |
| Thumbnail burst | 240 × `PreviewCache.image` at 320 px (embedded-preview path + cache write) | < 60 s |
| Catalog reopen | close + reopen + list 240 assets | < 30 s |
| Export | 24 verified JPEG deliveries (≤ 1 MB cap, EXIF patch + XMP splice + re-read verify) | < 60 s |

Budgets are deliberately generous for shared CI runners; they exist to
catch order-of-magnitude regressions (e.g. accidental per-file full
RAW decodes while browsing, N+1 catalog queries), not to micro-tune.
Tighten them once a local Apple Silicon baseline exists.

## Results

### CI run 53144171630 on `c4a567e` (2027-01-01, macos-15 arm64)

Full suite: **33 tests, 0 failures**. Benchmark block as published in
that run's diagnostics check-run:

| Operation | Measured | Budget |
|---|---|---|
| Ingest scan + SHA-256 (240 files, in place) | **1.18 s** (203 files/s) | < 60 s |
| Thumbnail burst 320 px via PreviewCache (240) | **4.06 s** | < 60 s |
| Catalog close + reopen + list 240 | **< 0.01 s** | < 30 s |
| Export 24 verified JPEGs (≤ 1 MB cap) | **0.43 s** | < 60 s |

Reading the numbers honestly:

- The synthetic JPEGs are written by ImageIO's encoder and carry **no
  embedded EXIF thumbnail**, so the thumbnail burst exercised the
  worst case (bounded decode + cache encode, ≈ 17 ms/file). Real
  camera files take the embedded-preview path and are faster. The
  zero-full-decode guarantee for RAW is unchanged and asserted by
  `testBrowseThumbnailNeverFullDecodes`.
- Budgets sit well above measured values on purpose: they are
  regression tripwires on shared runners (catching accidental
  full-decode browsing or quadratic scans), to be tightened against a
  local Apple Silicon baseline.
- These are pipeline-shape numbers from a shared CI runner, not a
  promise of speed on the owner's drives. Re-run locally against a
  real SSD folder before drawing production conclusions.

## How to run locally

```sh
xcodebuild test -scheme PHOTO -destination 'platform=macOS,arch=arm64' \
  -only-testing:PHOTOTests/PHOTOTests/testBenchmarkIngestThumbnailsReopenExport
```

Timings print to the test log and (on CI) to `$RUNNER_TEMP/photo-benchmarks.txt`.

## Deliberately not measured in CI

- **RAW decode throughput**: needs licensed RAF fixtures on the
  owner's machine (docs/13 §9 mechanism); CI has no RAW corpus and
  must not fake one. The LibRaw gate (docs/15) depends on this data.
- **Memory footprint**: wall-clock budgets + the zero-full-decode
  assertion in Browse tests are the CI-level guard; footprint profiling
  (`vmmap`/`footprint`) is a local activity.
- **Concurrent copy-ingest**: single-threaded by design in v1.0/v1.1;
  revisit only with profile evidence.
