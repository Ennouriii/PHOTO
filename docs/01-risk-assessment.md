# 01 — Risk Assessment & Proposed Solutions

Severity = impact × likelihood before mitigation. Every risk names the
*verification* that proves the mitigation works. Priority order follows the
owner's list: data integrity → metadata integrity → RAW compatibility →
external-SSD reliability → performance → export correctness → size → UI.

| # | Risk | Sev. | Mitigation (decision) | Verification |
|---|---|---|---|---|
| R1 | Original photo silently overwritten/corrupted | **Critical** | Originals are read-only to the app: ingest *copies* (never moves by default), metadata writes go to XMP sidecars for RAW; embedded writes only on explicit user action with pre-write backup + atomic replace + post-write verify + rollback ([05](05-metadata-sidecar-and-colour-labels.md)) | Fault-injection tests: kill mid-write, corrupt temp file → original hash unchanged |
| R2 | Metadata writer destroys unknown EXIF/IPTC/XMP | **Critical** | Surgical writers only; unknown namespaces preserved (XML DOM for sidecars); ExifTool as CI *oracle*; no "rewrite whole file" paths; gate: bundled full writer only after licence sign-off ([08](08-dependencies-and-licences.md)) | Round-trip corpus: tag-diff before/after must show *only* intended fields ([05](05-metadata-sidecar-and-colour-labels.md)) |
| R3 | Full RAW decode in Browse melts large shoots | High | Browse path = embedded JPEG/thumbnail via ImageIO only; full decode confined to Refine ([04](04-raw-pipelines.md)) | Perf test: 5,000-image contact sheet; decode counter must stay 0 in Browse |
| R4 | Refine colour/WB differs unexpectedly from camera preview | High | Start Refine from EXIF camera WB; A/B "camera JPEG" overlay; hybrid Apple-RAW/LibRaw decision gated by DeltaE measurements on real X-H2S/X-T2 fixtures ([04](04-raw-pipelines.md)) | M2 measured report per fixture; documented expected variance |
| R5 | Lossy-compressed RAF unsupported by chosen decoder | High | Support matrix per compression variant (uncompressed / lossless / lossy) × decoder (Apple, LibRaw); lossy-RAF falls back to Apple path or clear "preview only" state — never silent wrong pixels ([04](04-raw-pipelines.md)) | Fixture matrix must pass 100% for uncompressed+lossless pre-production |
| R6 | Wrong photo relinked after drive/folder change (duplicate filenames) | **Critical** | Tiered identity + scored candidates; filename alone never enough; ambiguity always asks the user ([06](06-external-volumes-and-relinking.md)) | Scenario tests: rename volume/folder, replace drive, duplicate names, missing files |
| R7 | Catalog corrupt / lost → archive unreachable | High | WAL SQLite, `foreign_keys=ON`, nightly + pre-migration backups with integrity check (`PRAGMA integrity_check`, checksum manifest); catalog is *rebuildable* by rescan ([03](03-catalog-database-and-storage.md)) | Corrupt-copy restore drill; rescan-rebuild equivalence test |
| R8 | Colour labels/ratings lost or mangled between apps | Medium | Standard fields only (`xmp:Rating`, `xmp:Label`) with stable internal IDs; unknown labels preserved verbatim, never overwritten silently ([05](05-metadata-sidecar-and-colour-labels.md)) | Round-trip fixtures incl. unknown label ("Lavender"), `-1` reject semantics |
| R9 | Max-JPEG-size export ships oversize or destroys quality | High | Bounded binary search on quality, verify final bytes, configurable quality floor, explicit failure UX ([07](07-export-max-jpeg-size.md)) | Property tests across corpus: output ≤ limit whenever success is claimed |
| R10 | Rust added where Apple frameworks already win (complexity, binary size) | Medium | Rust only behind benchmark gate; low-frequency C-ABI boundary; no Rust UI/DB ([02](02-architecture-overview.md)) | M1/M5 benchmarks published in CI step summaries |
| R11 | Licence contamination (LibRaw GPL packs, Exiv2/ExifTool GPL) | High | Licence table with ship/oracle/reject verdicts; demosaic GPL packs banned; legal review gate before any bundling ([08](08-dependencies-and-licences.md)) | `THIRD_PARTY_NOTICES` generated from pinned sources; CI fails on GPL linkage scan |
| R12 | CI logs/toolchain drift hides failures | Medium | Reports via step summary + check runs (log-download proved unreliable); pin Xcode 16.4 / Swift 6.1.2 in CI; probe job template retained ([00](00-environment-verification.md)) | M1 exit criteria include a deliberately failing-test drill |
| R13 | Camera-support creep (giant database, bogus downloads) | Medium | User-configured body list; check decoder support first; downloads only with reason/size/source/licence/checksum; offline after setup ([09](09-camera-support-and-test-fixtures.md)) | Invalid-pack rejection tests; storage-used accounting test |
| R14 | Test fixtures bloat repo / licence-tainted samples | Medium | Fixtures outside app/build/git bulk history; manifest with source+licence+sha256; selective fetch ([09](09-camera-support-and-test-fixtures.md)) | CI fixture fetch verifies checksum; `git lfs` size check |

## Architecture-level responses (summary)

- **Separate the dangerous from the routine:** reading is cheap and safe
  (ImageIO); writing and full RAW decode are gated, backed-up, verified.
- **Make the catalog expendable, originals sacred:** every catalog fact can be
  rebuilt from files on the SSDs + sidecars; sidecars travel with originals.
- **Never guess identity:** scoring + user confirmation for relinks; scoring is
  stored (`relink_candidates.score_json`) so decisions are auditable.
- **Measure before optimising:** M5 benchmarks decide Rust scope; M2 colour
  measurements decide the RAW engine.
