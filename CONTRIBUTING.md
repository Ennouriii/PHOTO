# Contributing to PHOTO

Thanks for your interest. PHOTO is a small, deliberately scoped native macOS
photo manager — contributions that protect originals, preserve metadata, and
keep the app offline and dependency-light are especially welcome.

## Ground rules (in priority order)

1. **Never modify an original silently.** Any feature touching user photos must
   be atomic (backup → temp → verify → replace) or catalog-only.
2. **Never drop metadata.** Unknown EXIF/IPTC/XMP fields must survive edits.
3. **Browse never full-decodes RAW.** Embedded previews only; full decode is
   Refine's job.
4. **No new dependencies without a licence/maintenance/security evaluation**
   (see `docs/08-dependencies-and-licences.md`). Rust must pass its benchmark
   gate (≥15% or ≥2× on a defined workload) before any new component.
5. **No scope creep from the non-goals list** — no cloud, accounts, AI
   features, video, masking/retouching, publishing, or duplicate macOS
   functionality. PHOTO is not another Lightroom.

The full rationale lives in `docs/README.md` (principles) and
`docs/01-risk-assessment.md` (risk register).

## Development setup

Requirements:

- macOS 15 or later, Apple Silicon
- Xcode 16.4+ (Swift 6)
- Stable Rust toolchain (`rustup default stable`) for the bridge library

```sh
git clone https://github.com/Ennouriii/PHOTO.git
cd PHOTO
cargo test --manifest-path Rust/photocore/Cargo.toml
xcodebuild build-for-testing -project PHOTO.xcodeproj -scheme PHOTO \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/dd
scripts/package-dmg.sh            # Release app + DMG in build/package/
```

## Tests

CI (GitHub Actions, `macos-15`) runs on every push: Rust tests, the full Swift
suite, a launch smoke screenshot, and DMG packaging. Please make sure your
change keeps CI green, and add tests for behaviour you change — especially:

- metadata round-trips (read → modify one field → write → re-read → compare),
- batch/offline queue behaviour,
- export size-cap and template behaviour,
- volume recognition and relink evidence.

Benchmarks (`testBenchmarkIngestThumbnailsReopenExport`) act as regression
budgets; if your change moves a number materially towards its budget, profile
before/after and note it in the PR (see `docs/14-v11-benchmarks.md`).

Run the suite locally:

```sh
xcodebuild test -project PHOTO.xcodeproj -scheme PHOTO \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/dd
```

## Test fixtures

Never commit photographs. Licensed fixtures are fetched outside the repository
with SHA-256 verification:

```sh
scripts/fetch-fixtures.sh docs/fixtures/manifest.json   # → ~/PHOTO-fixtures
```

Synthetic images generated in code (the way `PHOTOTests` does it) are always
preferred for CI.

## Pull requests

- Branch from `main`; keep changes focused and describe *why*, not just *what*.
- Keep the diff reviewable: one concern per PR where possible.
- Update docs when behaviour changes; refresh section screenshots are automatic
  (`.github/workflows/screenshots.yml`), but mention UI changes in the PR.
- Commit style: short imperative subject, optional milestone tag in parentheses
  (e.g. `Add offline flush on volume reconnect (V11-M4)`).

## Reporting bugs

Use the bug-report template. Include your macOS version, PHOTO version, volume
type (internal / external SSD, filesystem), and exact reproduction steps.
Never attach original photos with private metadata unless asked — describe
instead, or reproduce with a generated file.

By participating you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).
