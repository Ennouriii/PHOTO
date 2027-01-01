# 00 — Development Environment Verification

Verified 2027-01-01 by executing a temporary probe job on the GitHub-hosted
`macos-15` runner for `Ennouriii/PHOTO` (run `53124798827`, branch
`arena/87350e9e-photo`). The probe workflow was removed afterwards and the
working tree restored byte-identical to base commit `06ce940`.

## 1. What exists

| Item | Verified value |
|---|---|
| Repository | `Ennouriii/PHOTO`, public, default branch `main`, remote `origin` = `https://github.com/Ennouriii/PHOTO.git` |
| Existing content | Stub only: `README.md` ("# EQMacEduc") and `.github/workflows/build.yml` (`macos-15`, prints versions, lists files) |
| Workflow | "Build EQMacEduc" (id `465916301`), active; successful runs on `main` and on this branch |
| Runner OS | macOS **15.8.3** (Build 24H241), Darwin 24.6.0, **arm64** |
| Xcode | **16.4** (Build 16F6) |
| Swift | **6.1.2** (`swiftlang-6.1.2.1.2, clang-1700.0.13.5`, target `arm64-apple-macosx15.0`) |
| SDKs | macOS SDK **15.5** (24.5) is the default; iOS/tvOS/watchOS/visionOS 18.5/26.5 SDKs also present but unused |
| Clang | Apple clang 17.0.0 |
| Rust | **rustc/cargo 1.100.1**, toolchain `stable-aarch64-apple-darwin` (default) — preinstalled, no `rustup` install step required |
| SQLite | CLI **3.53.4**; system `pkg-config` sqlite3 **3.43.2** (link the system library; see [08](08-dependencies-and-licences.md)) |
| CMake / Make / pkg-config / git / python3 | 4.5.1 / GNU Make 3.81 / 3.0.11 / 2.56.1 / 3.15.3 |
| Homebrew | 7.0.21 (can install `libraw`, `exiftool`, etc. in CI jobs if a milestone needs them) |
| GUI session | `launchctl print gui/<uid>` succeeds; `DISPLAY` unset. Apps can be launched headlessly with `open -n` (same technique as the owner's SawTone CI scripts), and screenshots captured with `screencapture` |

## 2. What does **not** exist (precisely)

| Capability | State |
|---|---|
| Interactive local macOS desktop in this sandbox | ❌ This agent sandbox is Debian 12 x86_64 with no Swift/Rust/Xcode. Native build/run/test happens **only** on GitHub `macos-15` runners |
| Persistent virtual Mac / Codespace / self-hosted runner | ❌ None reachable (`gh codespace list` empty; no self-hosted runners visible) |
| `exiftool` on runner by default | ❌ Not installed (`brew install exiftool` works in CI; used as *test oracle*, not shipped — see [05](05-metadata-sidecar-and-colour-labels.md)) |
| `libraw` on runner by default | ❌ Not found via pkg-config (`brew install libraw` works in CI for the M2 prototype) |
| Attached external SSDs / cameras on CI | ❌ None. Storage/RAW behaviour needing real hardware is tested with fixtures + temp volumes on the owner's Mac |
| Code signing / notarization | ❌ No certificates configured in the stub workflow. Local/CI builds are ad-hoc signed; distribution signing is a later, explicit milestone |
| Runner log download reliability | ⚠️ `gh run view --log` / artifact-log endpoints intermittently failed (TLS EOF). **Mitigation used and adopted as standard:** write reports to `$GITHUB_STEP_SUMMARY` and/or a check-run summary — this probe's full output was retrieved that way |

## 3. Consequences for the workflow

1. **CI is the macOS build/test machine.** Every milestone gate in
   [10](10-first-prototype-milestones-and-tests.md) is expressed as a CI job
   (build → unit/integration tests → step-summary report → screenshot artifact
   where UI is involved), following the proven pattern of the owner's SawTone
   project (`xcodebuild build-for-testing … -destination 'platform=macOS,arch=arm64'`).
2. **New workflow files need one push to register** before `gh workflow run`
   can dispatch them (observed 404 on first dispatch attempt, then registered).
3. **Ephemeral runners** (≈44 GiB free on the system volume during the probe):
   no multi-GB fixture bundles *inside* CI images; fixtures are fetched
   selectively by checksum (see [09](09-camera-support-and-test-fixtures.md)).
4. **No internet dependency at runtime** for the product; CI jobs may fetch
   toolchains/fixtures, the shipped app must not.

**Verdict:** the GitHub-connected macOS environment is real and sufficient for
native Swift 6 + Rust development, automated tests, and headless UI
verification. Its limits (no real SSD/camera/TCC persistence) shape — but do
not block — the enclosed plan.
