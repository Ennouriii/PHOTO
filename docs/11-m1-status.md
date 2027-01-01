# 11 — M1 Status: Environment & Architecture

**Status:** Complete for the M1 exit criteria in [10](10-first-prototype-milestones-and-tests.md).
**Approved:** 2027-01-01
**Verification runs:** `53125731697` on commit `13430b3`; final verified code commit `f474191` in run `53125946349` (branch `arena/87350e9e-photo`)

## Implemented

- `PHOTO.xcodeproj` with a shared `PHOTO` scheme, native SwiftUI app target, and hosted `PHOTOTests` XCTest target.
- Minimal running app shell that displays the approved module map and calls the Rust bridge. It is a participation/smoke skeleton only; it is not the ingest/browse/cull prototype.
- `Rust/photocore`, a dependency-free Rust static library with a narrow C ABI (`photocore_abi_version`, `photocore_batch_fnv1a64`).
- An Xcode build phase that builds the Rust release static library before compiling/linking the app.
- A safe Swift `RustBridge` facade. A first version escaped pointers obtained from small `Data` values outside `withUnsafeBytes`; M1 review caught that lifetime bug before acceptance. The shipped wrapper now flattens chunks into one contiguous `[UInt8]`, passes lengths separately, and calls Rust inside nested `withUnsafeBufferPointer` scopes.
- GitHub Actions on `macos-15`: toolchain report, `cargo test`, `xcodebuild build-for-testing`, hosted unit tests without rebuilding, headless launch/screenshot, screenshot artifact, log artifact, and a diagnostics report.
- Local/CI code signing is manual ad-hoc (`CODE_SIGN_IDENTITY="-"`), matching the proven CI pattern for this repository family. Distribution signing/notarization is not part of M1 and remains a later explicit decision.

## Verified evidence

CI runs `53125731697` and `53125946349` completed successfully with every step green. The final run's diagnostics check recorded: `Executed 5 tests, with 0 failures` for `PHOTOTests`.

1. Report toolchain versions — macOS 15.8.3, Xcode 16.4, Swift 6.1.2, Rust 1.100.1 as verified in [00](00-environment-verification.md).
2. Rust unit tests (`cargo test --manifest-path Rust/photocore/Cargo.toml`).
3. `xcodebuild build-for-testing` for `PHOTO` scheme on `platform=macOS,arch=arm64`.
4. Hosted Swift unit tests (`xcodebuild test-without-building`, five tests covering ABI version, empty input, known FNV-1a vectors, chunk concatenation, and the module skeleton).
5. Headless launch smoke test and screenshot; final `PHOTO-M1-screenshot` artifact is 126,825 bytes and `PHOTO-M1-logs` is 15,640 bytes. The screenshot script fails CI if the process does not start or the PNG is empty.

The sandbox could not download the artifact zip (the same results-receiver EOF seen for raw logs), so the screenshot was verified by the CI script and artifact metadata rather than visual inspection from Linux. The workflow no longer depends on log downloads for future diagnosis: it uploads `PHOTO-M1-logs` and publishes a `PHOTO M1 Diagnostics` check-run summary.

## Deliberately not in M1

- No folder ingest, SQLite catalog implementation, contact sheet, culling workflow, sidecar writer, Refine renderer, LibRaw adapter, relinking UI, or export implementation yet — those are the P0/M2–M6 items already specified.
- No GRDB decision yet; M1 adds no persistence dependency.
- No bundled ExifTool/LibRaw/Exiv2 and no GPL code is linked. The Rust crate currently has zero third-party dependencies.
- `photocore_batch_fnv1a64` is an FNV-1a smoke checksum for ABI validation only, not a cryptographic fingerprint and not a production-performance claim. Any production Rust expansion still requires the benchmark gate in [02](02-architecture-overview.md).

## M1 exit-criteria mapping

| Criterion (doc 10) | Evidence |
|---|---|
| CI green on `macos-15` | Runs `53125731697` and `53125946349`: success |
| `xcodebuild build-for-testing` | Compile step success on the arm64 destination |
| Unit tests | Rust `cargo test` and hosted Swift `PHOTOTests` success |
| Rust staticlib smoke link | Xcode Rust build phase + Swift call from the running app and tests |
| Versions pinned/reported | Workflow toolchain report step; verified versions in doc 00 |
| Headless launch screenshot artifact | `PHOTO-M1-screenshot` artifact produced; process/PNG checks in `scripts/ci-screenshot.sh` |
