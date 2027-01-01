# 08 — Dependencies & Licences

Verified 2027-01-01 from primary sources (project repositories/README/COPYRIGHT,
Homebrew formula). **Not legal advice.** Licence texts of the *pinned versions
actually adopted* govern; a `THIRD_PARTY_NOTICES` file must be generated from
those sources before any external distribution, and R11's gate ([01](01-risk-assessment.md))
requires human licence sign-off for every "Ship" row marked ⚠️.

| Component | Role | Licence (verified) | Verdict |
|---|---|---|---|
| Apple frameworks: ImageIO, Core Image/`CIRAWFilter`, Accelerate, Foundation, DiskArbitration, UniformTypeIdentifiers, AppKit/SwiftUI | Browse previews, fast metadata read, Refine RAW render (candidate), volume detection, UI | Apple platform terms (system-provided) | ✅ Ship (system) |
| SQLite (system `libsqlite3`, pkg-config 3.43.2 on runner; macOS ships its own) | Central catalog | Public domain (SQLite authors) | ✅ Ship (system library; do not bundle amalgamation in v1) |
| GRDB.swift (candidate Swift wrapper over SQLite) | Typed records, migrations, observation | MIT | ⚠️ Ship *if adopted* — candidate only; alternative is a thin direct-C-API layer (zero dependency). Decide at M3 prototype; GRDB supports Swift 6.1/Xcode 16.3+, WAL concurrency, and keeps schema owned by us (raw `CREATE TABLE` migrations) |
| LibRaw | Full RAW decode (candidate Refine engine) | **Dual: LGPL-2.1 *or* CDDL-1.0** (choose one; COPYRIGHT, LibRaw repo). Contains dcraw-derived code excluding RESTRICTED parts; DCB/FBDD BSD-3-clause; X3F BSD-style; Adobe DNG SDK pieces MIT. **No commercial licence exists any more** | ⚠️ Conditional: if adopted, document **CDDL-1.0** choice (permissive static-linking/file-level copyleft) or LGPL-2.1 via shared `.dylib` + relinkability. Attribution required either way. **GPL demosaic packs (`LibRaw-demosaic-pack-GPL2/GPL3`) must never be linked** — they would GPL-contaminate the build |
| ExifTool (Perl) | Metadata read/write oracle | ⚠️ **Internally inconsistent upstream:** repo `LICENSE` is GPL-3.0 text and GitHub labels GPL-3.0, while README says "same terms as Perl (Artistic License or GPL)" and Homebrew records `Artistic-1.0-Perl OR GPL-1.0-or-later` | 🧪 **CI/test oracle only in v1** (`brew install exiftool` in jobs). Bundling requires written clarification/licence review + bundling a Perl runtime (≈ size cost). Do not bundle on assumption |
| Exiv2 | Alternative C++ metadata library | GPL-2.0-or-later (SPDX headers in shipped source; wiki says "GPLv2 only" — same class of inconsistency) | ❌ Reject for linking in v1 (GPL obligations for a closed binary). Revisit only with licence sign-off |
| Rust crates (only if M5 gate passes): `sha2`/`blake3`, `rayon`, `walkdir` | Checksums, parallel scan, bulk walk | sha2: MIT/Apache-2.0 (RustCrypto); blake3: Apache-2.0/MIT/CC0-1.0; rayon: MIT/Apache-2.0; walkdir: Unlicense/MIT — **exact terms re-verified at pin time** from crates.io/`cargo metadata` | ⚠️ Ship only crates that pass the [02](02-architecture-overview.md) benchmark gate; notices generated mechanically |
| UniFFI (candidate Rust⇄Swift bridge) | FFI generation | MPL-2.0 | ⚠️ Alternative to hand-written C ABI. Prefer hand-written narrow C ABI first (fewer deps); UniFFI only if surface grows |
| libjpeg-turbo | Finer-grained JPEG quality control (candidate) | BSD-style (zlib/libjpeg terms) | ⚠️ Only if ImageIO's float quality proves too coarse for [07](07-export-max-jpeg-size.md) at M6 gate |
| SwiftData | Persistence | Apple platform | ❌ Reject for catalog: schema ownership/portability and multi-process WAL control favour explicit SQL (see [03](03-catalog-database-and-storage.md)) |

## Rules

1. No new dependency without: licence text archived, size/perf justification,
   and an entry in this table. Smallest sufficient dependency wins.
2. GPL anything is **test-oracle-only** until a human licence review says
   otherwise. "It works" is not a licence.
3. Every shipped third-party component appears in `THIRD_PARTY_NOTICES`
   with version, source URL, licence, and (for LibRaw) the elected licence.
4. Apple system frameworks are preferred over vendored code whenever
   capability is comparable (RAW via `CIRAWFilter` is the prime example).
