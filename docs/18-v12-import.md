# 18 — v1.2 import redesign: catalogs, card-source review, remembered destinations

*Status: implemented on branch `arena/9a532475-photo` following owner
feedback (2027-01-01) that the v1.0/v1.1 Ingest module was too
folder-driven compared with a Lightroom-style import flow.*

## Problem with the old flow

01 Ingest presented two buttons — *Scan Folder in Place…* and
*Copy-Ingest from Card…* — each opening folder panels (source, then
destination) and immediately scanning/copying everything found. There
was no review step, no destination memory, and no way to create or
switch catalogs. A photojournalist coming off a card thinks in volumes
and selects, not in folder trees.

## New flow

```text
Create/Open Catalog → 01 Import: pick card + destination
→ 02 Browse (Import Review): select photos
→ Copy Selected (SHA-256 verified) → 03 Cull
```

### Catalogs

- A catalog is a **`.photo` package directory** containing
  `catalog.sqlite3` (same schema, `user_version` 1 — no migration).
  Plain `catalog.sqlite3` files and the historical Application Support
  catalog remain openable (`CatalogStore.databaseURL(forCatalogLocation:)`).
- Settings → Catalog: current catalog name/path, **Create New Catalog…**
  (parent folder + name prompt → `<name>.photo` package), **Open
  Catalog…**, **Use Default Catalog**, and recent catalogs (last 5).
- The current catalog path persists (`currentCatalogPath`); switching
  closes the old store, rebuilds the preview cache against the new
  store, clears selection/drafts, reloads, and re-runs volume
  recognition. A failed open falls back to reopening the previous
  catalog.
- Photographs are **never stored inside SQLite**: Copy mode copies them
  into the chosen library folder and indexes the copies — the same
  Lightroom model (managed library folder + catalog references).

### Source: the card is enough

- 01 Import lists mounted volumes (`VolumeIdentity.mountedCandidates`)
  as selectable source cards: icon by type (SD card / external /
  internal), name, root path, photo count (counted for card-like
  volumes), capacity/free space.
- Card-like = removable volume or a `DCIM` folder at the root
  (`VolumeCandidate.isRemovable` added in v1.2). Selecting the volume
  scans its root recursively — no drilling into card folders.
- Custom Folder remains as a fallback for internal folders. The last
  source volume root is remembered and preselected on return.

### Destination: chosen once, remembered

- Copy to Library (default) or Add in Place, segmented.
- Destination folder field + picker + **Recent** menu (last 5,
  `importDestinationPath`/`importDestinationHistory` persisted).
- Organize: destination only / **date folders (YYYY/MM/YYYY-MM-DD)** —
  the default — / a named subfolder. Mode, organize kind and subfolder
  name persist across launches.
- File-type filter for review: All / RAW only / JPEG only.

### Browse becomes the review screen

`beginImportReview()` scans candidates (`IngestService.scanCandidates`
— enumeration + file attributes + ImageIO property reads only, no
decode), badges photos already in the catalog (same volume+relative
path, or same filename+size), selects all by default, and switches to
02 Browse in Import Review mode:

- thumbnail grid from embedded previews only (`BrowsePipeline.thumbnail`,
  RAW-safe), checkbox selection, RAW/JPEG and Already-Imported badges;
- Select All Shown / Select None / Deselect Already Imported;
- selected count and total MB; destination summary;
- **Copy N Photos** (or Add N Photos) with progress + cancellation.

`IngestService.importCopy` copies only selected candidates, verifies
SHA-256 after every copy, indexes destination copies, and never
overwrites: an existing destination file with identical contents is
re-verified and indexed (`skippedExistingVerified`); different
contents are skipped and reported. Card originals are never modified.
On completion the review closes, newly imported assets stay batch-
selected, and (by default) the UI lands in 03 Cull.

### Shared indexing core

`scan()` (in-place and copy-ingest) was refactored onto a private
`indexFile(at:jobID:sha256:store:)` helper, also used by `importCopy`,
so all three paths register volumes/folders/assets/metadata
identically. Existing ingest tests cover the refactor.

## Icons

- New macOS app icon: aperture-blade mark on a dark gradient squircle
  (`PHOTO/Assets.xcassets/AppIcon.appiconset`, generated at
  16–1024 px), wired via `ASSETCATALOG_COMPILER_APPICON_NAME`.
- Section 01 renamed **Ingest → Import** with a tray-and-arrow icon;
  remaining sidebar icons were already SF Symbols and stay consistent.

## Tests (38 total)

- `testImportCopySelectedOnlyVerifiesAndIndexes` — selection honored,
  verified copies indexed, card originals untouched, re-import
  deduplicates by SHA-256.
- `testImportCopyCancellationCopiesNothing`
- `testOrganizeRelativePathByDateAndSubfolder`
- `testCatalogDatabaseURLResolution`

## Lifecycle notes

- `AppState.store` became a `var` to support catalog switching;
  `previewCache` is rebuilt against the active store.
- One-way navigation: `AppState.pendingSection` consumed by
  `ContentView.onChange` (Import → Browse review → Cull; Settings →
  Manage Catalog).
- Demo seeding for the screenshot tour now scans into whichever
  catalog is active (default at launch), unchanged in spirit.
