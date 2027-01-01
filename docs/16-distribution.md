# 16 — Distribution: Developer ID, hardened runtime, notarization (v1.1 §8)

*Status: investigation complete. Signing/notarization infrastructure is
non-blocking for development (per directive); personal use stays viable
today via source builds and the ad-hoc DMG.*

## Current state (v1.0.0 / v1.1)

- Builds are **ad-hoc signed** (`CODE_SIGN_IDENTITY = "-"`, team unset).
- `scripts/package-dmg.sh` produces `PHOTO-<version>-arm64.dmg`,
  verifies it with `hdiutil verify`, and tolerates ad-hoc signature
  checks (`codesign --verify` warning-tolerant).
- Gatekeeper path for strangers: right-click → Open (or Privacy &
  Security → Open Anyway) on first launch. Fine for personal use.

## Hardened Runtime — enabled in v1.1

`ENABLE_HARDENED_RUNTIME = YES` is now set on all targets. Verifiable
locally with:

```sh
codesign -dv --verbose=4 PHOTO.app   # look for "flags=...runtime"
```

Notes:
- The Rust component is a **static** library linked into the app binary,
  so library-validation (a hardened-runtime restriction) does not
  affect it; there are no separately loaded dylibs to validate.
- SQLite is linked from the SDK (`-lsqlite3`); no JIT-entitlement
  features are used. No entitlements file is required for the current
  capability set (file access is user-driven via panels), but a
  notarization submission should ship one explicitly — see below.

## When the owner enrols in the Apple Developer Program ($99/yr)

1. Create/sign with a **Developer ID Application** certificate
   (Xcode → Settings → Accounts, or manual CSR flow). Set
   `CODE_SIGN_IDENTITY` + `DEVELOPMENT_TEAM` in the project (do not
   commit team-specific secrets; certs live in the keychain, CI uses
   an encrypted certificate keychain — a separate workflow concern).
2. Add an entitlements file with only what's needed (e.g.
   `com.apple.security.cs.allow-jit` is **not** needed; if file access
   gets sandboxed later, user-selected read/write entitlements apply).
3. Archive → sign with Developer ID → `xcrun notarytool submit
   PHOTO.zip --apple-id … --team-id … --password app-specific` →
   `xcrun stapler staple PHOTO.app`.
4. Notarize the **DMG** too (or staple the app, then build the DMG
   from the stapled app; first-launch over the network still consults
   the ticket either way).
5. `spctl -a -t open --context context:primary-signature PHOTO.app`
   must pass before publishing a release asset.

## Update/upgrade mechanism

- **v1.1 (now):** manual DMG replacement. The catalog is a versioned
  SQLite file (`user_version`), so upgrades migrate in place; originals
  are never touched by updates. This is the correct scope for personal
  use and adds zero dependencies.
- **Sparkle** (the standard macOS updater) was considered and deferred:
  §10 requires licence/maintenance/security evaluation before adding a
  dependency, and an auto-updater is only meaningful once builds are
  Developer-ID signed + notarized (unsigned apps can't reliably
  self-update under Gatekeeper). Revisit after enrolment; the
  evaluation checklist lives in docs/08.

## Personal-use viability (directive requirement)

Nothing above blocks development or personal use:
- `xcodebuild` from source (free Apple ID personal team works), or
- the ad-hoc DMG from GitHub Releases with the right-click-open path.
