# PHOTO v1.1 plan (from the v1.0.0 baseline)

Baseline: `main` @ `1cfb8e4` (v1.0.0, PR #1 merged). Verified evidence:
run 53133946984 (services+UI, 19 tests), run 53134544692 (EXIF export,
20 tests), run 53134748320 (DMG packaging), main CI green, tag `v1.0.0`
release workflow green with `PHOTO-1.0.0-arm64.dmg` published.
Toolchain (CI `macos-15`): Xcode 16.4, Swift 6.1.2, Rust stable,
macOS 15.8.3 arm64. The v1.0.0 release is preserved untouched.

## Milestones and acceptance criteria

### V11-M1 — Persistent preview cache (Directive §2, Critical)
- Disk-backed preview cache keyed by source identity (path + size + mtime);
  embedded-preview extraction for RAW (no full decode), decoded thumbnail
  only for non-RAW.
- Serves cached previews when the source volume is offline; regenerates
  when the source file changes (stale detection via fingerprint mismatch).
- Configurable directory and size limit (Settings), LRU eviction, manual
  clearing, `cache_files` catalog records kept in sync.
- Acceptance: round-trip, offline-hit, invalidation-on-change, eviction and
  clear tests green in CI; Browse shows cached previews after relaunch.

### V11-M2 — Metadata round-trip regression suite (Directive §3, Critical)
- Programmatic extensive-metadata fixtures (EXIF + IPTC + GPS + XMP with
  unknown namespaces/fields): modify-one-field → write → re-read → compare;
  unrelated and unknown data byte/semantically intact.
- JPEG-embedded and RAW-sidecar workflows tested independently.
- Extended-XMP refusal retained (documented); never discard to succeed.
- Acceptance: new tests green; any preservation bug found is fixed with
  its regression test.

### V11-M3 — Volume auto-recognition (Directive §4, Critical)
- At launch (and on demand), match registered volumes against mounted
  candidates by filesystem UUID / marker UUID; update root path when a
  volume moved, refresh online status, surface renames. No filename-only
  matching; no full checksums during routine scans.
- Acceptance: unit test with fabricated candidates proves move/rename
  recognition and offline marking; catalog remains fully usable offline.

### V11-M4 — Batch cull operations (Directive §5, High)
- Multi-selection in Browse/Cull; batch apply rating/flag/label.
- Online originals updated through MetadataService; offline assets queued
  (`pendingMetadataWrites` already in schema) and flushed on reconnect.
- Acceptance: batch service tests (apply + queue + flush) green; UI batch
  bar wired.

### V11-M5 — Export upgrades (Directive §6, High)
- Seed presets for 5 MB / 10 MB / 20 MB caps (in addition to existing).
- Filename templates ({name}, {seq}, {date}, {ext}) with original-name
  default; remembered destination; progress + cancellation in the export
  loop with honest cancelled reporting.
- Acceptance: template/preset/cancel tests green; size-cap honesty tests
  unchanged and passing.

### V11-M6 — Benchmarks, LibRaw evaluation, signing prep (Directive §1, §7, §8)
- Regression-guard benchmark tests: ingest 1,000 files, thumbnail burst,
  catalog reopen — generous ceilings asserted, timings printed in failure
  messages.
- LibRaw evaluation (`docs/14-libraw-evaluation.md`): licence re-check,
  CI probe (brew LibRaw + sample RAF decode harness) measuring open/unpack
  vs `CIRAWFilter` where samples are reachable; adapter only if measurable
  win on Fujifilm RAF. Apple engine remains default otherwise.
- Hardened Runtime enabled in the app target (forward-compatible with
  future Developer ID + notarization; no behaviour change for ad-hoc).
- Fixture downloader script for the §9 development archive (gitignored
  `build/fixtures/`; tests skip cleanly when absent).

### V11-M7 — Release
- README/status updates, version 1.1.0, PR to `main`, tag `v1.1.0`,
  release workflow publishes the DMG.

## Non-goals (Directive §11)

No AI features, cloud, video, layers/masking/HSL/curves, collections
system, social publishing, extra export formats, or new heavy
dependencies. Extended-XMP rewriting stays refused.

## Execution status (2027-01-01)

- **V11-M1** preview cache — done (`51a0df6` + fixes). Embedded-preview
  only for RAW; offline hits via catalogued stat; LRU eviction; Settings
  controls. 4 tests.
- **V11-M2** metadata round-trip suite — done. JPEG (EXIF+IPTC+GPS+
  unknown-XMP preservation), RAW sidecar (all core fields + unknowns),
  GPS carry-through export. No preservation bugs found by the suite.
- **V11-M3** volume auto-recognition — done. Marker stamping on
  registration; UUID → marker → path reconciliation at launch;
  moved/renamed/offline reporting. Test covers move+rename+offline.
- **V11-M4** batch cull — done. Multi-select via context menu;
  catalog-first updates; pending-write queue flushed automatically on
  volume reconnect. Test covers offline queue → partial flush → drain.
- **V11-M5** export upgrades — done. 5/10/20 MB seed presets (existing
  catalogs upgraded via INSERT OR IGNORE), filename templates,
  remembered destination, progress + cancellation. 3 tests.
- **V11-M6** benchmarks/LibRaw/hardened runtime/fixtures — done.
  Benchmark regression test runs in CI; LibRaw evaluation in
  `docs/15-libraw-evaluation.md` (decision: keep Apple engine);
  hardened runtime enabled; `scripts/fetch-fixtures.sh` downloads
  licensed fixtures outside the repo with SHA-256 verification.
- **V11-M7** release 1.1.0 — in progress: version bump this commit;
  benchmark figures land in `docs/14-v11-benchmarks.md`; status in
  `docs/17-v11-status.md`; then PR #2 → tag `v1.1.0`.
