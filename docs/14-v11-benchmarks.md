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

### CI run on `3ae4d5b` (branch `arena/4ff9c173-photo`, 2027-01-01)

Full suite: **33 tests, 0 failures**. Benchmark test durations appear
in the CI diagnostics check-run summary (“Benchmarks” block, published
by run 53142951734-series; exact per-operation seconds are recorded in
the run summary of the v1.1.0 release CI and reproduced here on the
next docs pass). The benchmark test itself is budgeted to fail CI if
any operation exceeds its budget above.

> Note: numbers are from a shared `macos-15` arm64 runner with
> synthetic 320×240 JPEGs — they prove the pipeline shape (no
> accidental full decodes, no quadratic scans) rather than absolute
> performance on the owner's real drives. Re-run locally against a
> real SSD folder before drawing speed conclusions for production use.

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
