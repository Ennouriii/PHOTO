# 09 — Camera Support & Test Fixtures

## 1. Settings → Camera Support

The photographer configures *their own* bodies (`camera_bodies`: make, model,
nickname, role). There is no giant built-in camera database. For each
configured body the app reports **separate** capability rows — conflating
them is how false confidence happens:

| Capability | Source of truth |
|---|---|
| Model identified on ingest | EXIF make/model matched to configured body (unmatched still indexed, flagged "unconfigured body") |
| Embedded preview extraction | ImageIO can thumbnail this format (always expected; tested per fixture) |
| Full decode — Apple | `CIRAWFilter.supportedCameraModels` for the running OS |
| Full decode — LibRaw (if adopted) | `LibRaw::cameraList()` membership |
| Colour profile present | Installed profile pack / system profile |
| Lens correction profile present | Installed pack (if/when lens correction enters scope) |
| Test photos available | Fixture manifest entry (below) |

## 2. Resource downloads/imports — only when genuinely necessary

A download is offered only when a capability above is missing *and* a specific
resource fixes it. Every downloadable/importable item shows, before install:
**description · why it's needed · size · source · licence · SHA-256 ·
validation result · install status**, plus total "storage used by camera
resources" in Settings. Rules:

- Check universal decoder support first (Apple/LibRaw) — most bodies need nothing.
- Manual import accepts only declared kinds (profile/manifest formats);
  validation = magic bytes, size cap, JSON-schema/signature check where
  applicable, checksum match against its manifest entry. Invalid files are
  rejected with a reason and quarantined-never-installed.
- Removing an unused pack warns what breaks (capability rows flip back to
  preview-only) and requires confirmation.
- Offline once prepared: no check-ins, no accounts, no phone-home.

## 3. Test fixtures — separate, licensed, selective

Fixtures live **outside** the app target and build resources; they are not
bulk-committed to git. A small manifest (example:
[`fixtures/manifest.example.json`](fixtures/manifest.example.json)) records per
file: manufacturer, model, RAW format, compression variant, byte size, source
URL, licence (e.g. CC0 for raw.pixls.us samples), and SHA-256.
`scripts/fetch-fixtures.sh` downloads only the files a milestone selects and
verifies checksums before tests run.

Minimum M2 corpus: X-H2S {uncompressed, lossless, lossy} + X-T2
{uncompressed, lossless}, each with its companion camera JPEG when the source
provides one (colour reference), plus a metadata-rich JPEG and a sidecar pair
for M4. Additional bodies enter only via photographer need — the manifest is
the bill of materials, not a camera museum.
