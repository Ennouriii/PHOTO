# 20 — IPTC Photo Metadata (Core + Extension) mapping

*Status: implemented in PHOTO 1.3 (P3). `PhotoMetadata` carries the
full IPTC Core + the mapped Extension subset below; `MetadataService`
reads and writes every field through the existing unknown-field-
preserving DOM surgery, so fields PHOTO does not model survive every
write verbatim.*

## Field mapping

| UI section / `PhotoMetadata` field | XMP property | Shape |
|---|---|---|
| Description → `descriptionWriter` | `photoshop:CaptionWriter` | attribute |
| Description → `instructions` | `photoshop:Instructions` | attribute |
| Description → `dateCreated` | `photoshop:DateCreated` (read fallback `xmp:CreateDate`) | attribute, ISO 8601 |
| Creator → `creatorJobTitle` | `photoshop:AuthorsPosition` | attribute |
| Creator → `creditLine` | `photoshop:Credit` | attribute |
| Creator → `source` | `photoshop:Source` | attribute |
| Creator → contact fields | `Iptc4xmpCore:CreatorContactInfo` | structure: nested `rdf:Description` with `CiAdrCity`, `CiAdrRegion`, `CiAdrCtry`, `CiAdrPcode`, `CiAdrExtadr`, `CiEmailWork`, `CiTelWork`, `CiUrlWork` attributes |
| Rights → `copyrightOwners` | `plus:CopyrightOwner` → `plus:CopyrightOwnerName` | Seq of structures (`http://ns.useplus.org/ldf/xmp/1.0/`) |
| Rights → `usageTerms` | `xmpRights:UsageTerms` | Lang Alt |
| Rights → `webStatement` | `xmpRights:WebStatement` | attribute URL |
| Rights → `modelReleaseStatus` | `Iptc4xmpExt:ModelReleaseStatus` | closed-choice attribute |
| Rights → `propertyReleaseStatus` | `Iptc4xmpExt:PropertyReleaseStatus` | closed-choice attribute |
| Rights → `jobID` | `Iptc4xmpCore:JobID` (read also `JobId`) | attribute |
| Rights → `transmissionReference` | `photoshop:TransmissionReference` | attribute |
| Location → `city/stateProvince/country` | `photoshop:City/State/Country` | attributes |
| Location → `countryCode` | `Iptc4xmpCore:CountryCode` | attribute |
| Location → `sublocation` | `Iptc4xmpCore:Location` | attribute |
| Location → all of the above | `Iptc4xmpExt:LocationShown` | Bag of one LocationDetails structure (`City`, `ProvinceState`, `CountryName`, `CountryCode`, `Sublocation`, `WorldRegion` child elements) |
| Genre → `intellectualGenre` | `Iptc4xmpCore:IntellectualGenre` | attribute |
| Genre → `sceneCodes` | `Iptc4xmpCore:Scene` | Bag |
| Genre → `subjectCodes` | `Iptc4xmpCore:SubjectCode` | Bag |
| Genre → `personsShown` | `Iptc4xmpExt:PersonInImage` | Bag |
| Genre → `organisationsShown` | `Iptc4xmpExt:OrganisationInImageName` | Bag |
| (pre-existing) `caption/headline/creator/copyright/keywords` | `dc:description`, `photoshop:Headline`, `dc:creator`, `dc:rights`, `dc:subject` (+ `lr:hierarchicalSubject`) | as before |

Namespaces: `Iptc4xmpCore` = `http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/`,
`Iptc4xmpExt` = `http://iptc.org/std/Iptc4xmpExt/2008-02-29/`,
`xmpRights` = `http://ns.adobe.com/xap/1.0/rights/`,
`plus` = `http://ns.useplus.org/ldf/xmp/1.0/`.
Sources: IPTC Photo Metadata Standard property tables; Exiv2 XMP
reference tables for the IPTC Core/Extension namespaces.

## Semantics worth knowing

- **Location is written twice, read legacy-first.** The flat Core
  fields (`photoshop:City` …) and the `LocationShown` structure are
  both written from the same model values, so Photo Mechanic /
  Lightroom-style readers see either shape. On read, flat fields win;
  the structure only fills gaps. If another tool later edits only the
  structure, PHOTO keeps showing the flat values until they are
  cleared — the price of dual-writing, accepted deliberately.
- **Structure readers are shape-tolerant.** `structFields` scans
  attributes on the property, on a nested `rdf:Description`, child
  elements, and Bag/Seq `rdf:li` items (with or without
  `rdf:parseType="Resource"`), because writers disagree. Writers here
  always emit the canonical shapes above.
- **Verification is total.** `MetadataService.verify` now checks every
  IPTC field it writes; a write that would not read back equal is
  refused before it replaces the destination. The round-trip tests
  (`testIPTCMetadata...`) assert all fields on both the sidecar (RAW)
  and embedded-JPEG paths, plus unknown-field preservation.
- **Catalog persistence (schema v2).** `metadata_cache` gained an
  additive `extended_json` column holding the full `PhotoMetadata`
  JSON; v1 catalogues migrate in place (`ALTER TABLE … ADD COLUMN`,
  `user_version` 1 → 2) with no data loss. The dedicated columns stay
  authoritative for caption/headline/creator/copyright/GPS; the JSON
  snapshot contributes the IPTC fields on read.
- **Batch edits are patch-shaped.** `queueBatchMetadata` overlays
  only non-empty patch fields (existing semantics, extended to IPTC),
  so applying draft fields to a batch can never blank a field the
  draft leaves empty. Per-photo text (caption, headline, creator,
  copyright) is excluded from the batch button by design.
- **Modified-field indication.** The inspector/Metadata UI compares
  the draft with the as-loaded baseline; changed fields show an
  orange dot and the panel header shows “unsaved changes”.

## Deliberately not modelled (preserved verbatim when present)

`ArtworkOrObject` details, `RegistryId`, `DigitalSourceType`,
`PersonInImageWDetails`, `Genre` (CVTerm structure — use
`intellectualGenre` leaf text), PLUS licensor/licensee structures and
constraints, `LocationCreated` (creation vs shown), image regions,
Event/EventId. The DOM writer never touches elements it does not own,
so all of these round-trip untouched; modelling them is future work
that can reuse the same struct reader/writer helpers.
