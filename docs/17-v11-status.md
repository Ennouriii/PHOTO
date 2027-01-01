# 17 — v1.1 status and evidence

*Version 1.1.0 (branch `arena/4ff9c173-photo`, merged to `main` for the
release tag). Baseline preserved: v1.0.0 (tag `v1.0.0`, PR #1,
`1cfb8e4`) is untouched; v1.1 is additive and the catalog schema is
unchanged (`user_version` 1), so existing catalogs upgrade in place.*

## Directive mapping (§§1–10)

| Directive | Milestone | Evidence |
|---|---|---|
| §1 LibRaw evaluation | V11-M6 | `docs/15-libraw-evaluation.md`: licence (LGPL/CDDL, GPL demosaic packs banned), RAF coverage incl. lossy unsupported by LibRaw, Apple RAW 9 trajectory, measured-parity gate. Decision: keep Apple engine; `RefineService.rawImage()` boundary preserved; CI probe informational. |
| §2 Persistent preview cache | V11-M1 | `PreviewCache`: embedded-JPEG cache keyed by path+size+mtime+size-class; live stat wins, catalogued stat enables offline hits; changed source ⇒ new key (no stale serve); RAW = embedded preview only; LRU eviction; `cache_files` sync; Settings directory/limit/clear. 4 tests. |
| §3 Metadata integrity | V11-M2 | Round-trip suite: JPEG (EXIF+IPTC APP13+GPS+unknown XMP survive a one-field edit byte-for-byte), RAW sidecar (caption/rating/headline/creator/copyright/keywords/label + custom namespaces), GPS through export. **No preservation bugs found.** Extended-XMP refusal unchanged. |
| §4 SSD/catalog reliability | V11-M3 | `.photo-volume.json` marker stamped at registration; launch reconciliation UUID → marker → path; moves/renames reported; offline flagging; catalog fully usable offline; no routine checksums. Test: move+rename+offline. |
| §5 Ratings/labels interop | V11-M4 (+v1.0) | Batch rating/flag/label with offline queue; unfamiliar labels preserved verbatim end-to-end (v1.0 behaviour, re-verified by M2 suite). Photo Mechanic/Lightroom interop follows the XMP conventions documented in docs/05. |
| §6 JPEG delivery | V11-M5 | 5/10/20 MB seed presets (existing catalogs upgraded), filename templates `{name}{seq}{date}{ext}` (sanitized), remembered destination, progress + cancellation, honest cap failure (v1.0), originals never modified. 3 tests. |
| §7 Benchmarks | V11-M6 | Ingest/thumbnail/reopen/export timings in CI as regression budgets (`docs/14-v11-benchmarks.md`). RAW/memory/concurrency profiling deferred to owner hardware with fixtures — not faked. |
| §8 Distribution | V11-M6 | Hardened runtime enabled on all targets; Developer ID/notarization runbook in `docs/16-distribution.md`; manual-DMG updates for now, Sparkle deferred pending enrolment + dependency evaluation. |
| §9 Fixture archive | V11-M6 | `scripts/fetch-fixtures.sh`: selective download to `~/PHOTO-fixtures` (outside repo/Git), SHA-256 verified, placeholder entries refused. `.gitignore` covers in-repo copies. |
| §10 Architecture | all | Swift 6/SwiftUI/AppKit, SQLite catalog, Rust still behind its benchmark gate (ABI proof only), no new dependencies added in v1.1. |
| §11 Non-goals | all | Nothing from the banned list added: no AI, cloud, video, masking, HSL/curves, publishing, or duplicate macOS features. |

## Test evidence (macOS 15 CI, arm64)

- v1.0.0 baseline: 20 tests.
- v1.1: **33 tests, 0 failures** — including 4 cache tests, 3 metadata
  round-trip tests, 1 volume-recognition test, 1 batch/queue test,
  3 export tests, 1 benchmark test.
- Notable CI iterations (all on `macos-15`): cache-kind CHECK constraint
  and explicit no-create ImageIO keys (`93a8ade`), foreign-key parent
  for cache records (`76f9c6a`), await-hoisting in tests (`35a8384`).
  JPEG round-trip and GPS export passed on first contact with CI.

Key commits: M1 `51a0df6`, M2 `3ce44f1`, M3+fixes `93a8ade`,
M4/M5 `76f9c6a` (+`35a8384`), M6 `0368856`, M7a `3ae4d5b`.

## Honest limitations carried into 1.1

- Ad-hoc signing only (hardened runtime on; notarization awaits
  Developer Program enrolment — docs/16).
- Apple `CIRAWFilter` is the only RAW engine; LibRaw gated behind a
  measured-parity test on the owner's RAF files (docs/15).
- Export EXIF carry-over is JPEG-source-only (as in v1.0).
- Extended XMP (xmpNote) rewrites are still refused rather than risk
  data loss.
- Benchmarks are CI/synthetic regression budgets, not production
  hardware numbers (docs/14).

## Release

PR (branch → `main`), tag `v1.1.0`, GitHub Release with
`PHOTO-1.1.0-arm64.dmg` produced by `.github/workflows/release.yml`
(tests → package → verify → publish), same as v1.0.0.
