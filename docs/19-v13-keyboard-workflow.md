# 19 — Keyboard-first Browse/Cull workflow (audit follow-up)

*Status: P0 implemented on `arena/12ca8a66-photo` after the v1.1.2
functional audit (app now at v1.2.0). P1 (live Refine), P2 (geometry)
and the P4 sample intake landed in v1.3.0; the full IPTC metadata
model (P3) follows below. This document records the root-cause audit
so later phases don't regress to button-only workarounds.*

## Audit findings (root causes, not symptoms)

| Area | Finding | Root cause layer |
|---|---|---|
| Browse navigation | No arrow-key movement, no Space loupe at all | UI: zero keyboard handling existed |
| Browse/Cull preview | 320 px thumbnails everywhere, incl. Inspector | UI: `thumbnail(for:)` hardcoded; `PreviewCache` 1600/2560 kinds existed but were unused |
| Selection | Clicking a photo destroyed the batch; batch only via right-click | State: focus and batch were one concept (`select()` reset `selectionIDs`) |
| Cull rating | Picker + Save button only; nothing immediate | State: drafts only, no catalog write on rating |
| Refine | Sliders changed numbers only; render required a button, then JPEG-re-encoded at 1600 px | State/render wiring: `RefineService.render` existed but was not driven by draft changes |
| Refine controls | Brightness present; Highlights/Shadows/Whites/Blacks, crop and straighten absent | Engine model + UI |
| Metadata | 12 fields total; most IPTC Core/Extension fields unmapped | Data model + XMP mapping + UI |
| Keyboard | No shortcuts, no Help menu, nothing documented | App shell |

Rust, the catalog schema, volume identity, relink scoring and the
unknown-field-preserving XMP writer were audited and are **not** implicated.

## P0 implemented here

- **Central translator** (`PHOTO/Core/KeyboardShortcuts.swift`):
  pure `ShortcutKeyEvent + ShortcutContext → ShortcutAction`. One
  auditable map; unit-tested without UI. Text-field focus suppresses
  plain shortcuts; slider/stepper focus preserves arrow adjustment;
  Import Review, Export and Settings contexts route to `.none`.
- **Selection model split:** focus (`selectedAssetID`) is separate from
  the batch (`selectionIDs`) plus a range anchor. Plain click sets
  focus+batch; ⌘-click toggles; Shift-click/Shift+arrows extend a
  range from the anchor. `X` toggles the focused photo. Arrow
  navigation walks the *visible* (search-filtered) order, ↑/↓ by the
  measured grid column count, and the grid scrolls to the focus.
- **Loupe:** Space toggles a large preview (1600 px Browse, 2560 px
  Cull) from the existing `PreviewCache` — embedded previews for RAW,
  so browsing still never full-decodes. Arrow navigation continues
  inside the loupe with the same focused photo; ⌘+/⌘−/⌘0 zoom.
  Inspector now uses the same large-preview path.
- **Immediate culling:** Shift+1–5 rates, Shift+0 clears, P/R toggle
  Pick/Reject — all applied to the catalog immediately through the
  existing queued-write machinery (offline-safe), targeting the batch
  when the focused photo is in it. Explicit flag *clearing* needed a
  new store method (`queueFlagUpdates`) because a nil patch flag
  means "leave unchanged".
- **Documentation:** Help → Keyboard Shortcuts (⌘⇧?) and a Settings
  button show the live map from `KeyboardShortcutDocumentation`,
  which sits next to the translator so docs can't drift from code.
- **Tests:** 44 total (+6). Translator contexts (editing, controls,
  review/export gating), navigator math, documentation uniqueness,
  and flag set/clear persistence.

## Implemented in v1.3.0 (P1, P2, P3, P4 intake)

- **P1 Refine live pipeline:** sliders drive `RefineService` through a
  150 ms-debounced, generation-guarded render on one shared GPU
  `CIContext`; the preview is a CGImage rendered from the CI pipeline
  directly — no JPEG round-trip, no Render button. Controls are
  reordered White Balance → Light → Colour → Detail; the Brightness
  slider is gone (schema v2 keeps the stored value so v1.2.x
  adjustments render bit-identically); Highlights/Shadows use
  `CIHighlightShadowAdjust`, Whites/Blacks a computed `CIToneCurve`.
  Preview and export share `renderCIImage`, so parity holds by
  construction.
- **P2 Geometry:** straighten (−15°…15°, clockwise-positive) and a
  normalized crop rect (width/height/centre) live in the adjustments
  record, applied last in-pipeline (straighten about the centre, then
  crop in the straightened frame). The crop aspect lock defaults on
  and is enforced both at edit time and at render time against the
  true frame aspect. (The interactive overlay editor landed in v1.4 — see
  the addendum below.)
- **P3 IPTC metadata** (`docs/20`): `PhotoMetadata` gained the full
  IPTC Core set plus the mapped Extension fields (LocationShown
  structure, PersonInImage, OrganisationInImageName, release
  statuses) and PLUS Copyright Owner — all through the existing
  DOM-surgery writer, with total read-back verification. Catalog
  schema v2 (`user_version` 2, additive `extended_json` column with
  in-place v1 migration) persists the new fields. The Metadata UI is
  now collapsible sections (Description / Creator / Rights & usage /
  Location / Genre, people & subjects / Rating, flag & label) with
  Expand/Collapse All and orange modified-field dots against the
  as-loaded baseline. Batch application keeps patch semantics:
  non-empty fields only.
- **P4 intake:** see `docs/fixtures/xh2s-raf.md` and `docs/15`.
- **P4 Real-RAF gate:** samples received (see above); the open item
  is the on-Mac CIRAWFilter measurement via the fixture-gated tests.
  A lossy-compressed RAF sample is still wanted (LibRaw cannot open
  that variant at all). Synthetic RAF fixtures cannot close this.


## Addendum: v1.4 UX pass (owner feedback)

Owner-reported pain points after v1.3.0, fixed in 1.4.0:

- **Import unclear** → numbered Lightroom-style panels (Source /
  Destination / Review) with summaries; review screen gains a
  Destination sidebar; volumes/relink tucked into a maintenance
  disclosure.
- **Loupe "not 100%"** → the old percentage was relative to Fit. Now
  Fit / actual 100% / Fill modes (`LoupeZoomMode`), Space opens in Fit
  centred, double-click toggles Fit ⇄ 100%, and the loupe loads the
  full 4416 px embedded preview so 100% is native pixels.
- **Refine very slow** → previews decode at preview size (CIRAW
  `scaleFactor`, ImageIO thumbnails), decoded sources are cached by
  (file, decode-time adjustments), filters run at the preview extent,
  and the scheduler serializes renders (40 ms debounce, 1024 px fast
  pass + 1600 px settled pass). Export still renders natively.
- **Geometry crops when straightening** → root cause: with a full
  frame and the aspect lock on, `normalizedCropRect` forced
  `height = width / rotatedAspect`, cropping top/bottom after any
  rotation. A full-frame crop now stays full; explicit crops apply
  fractions to the straightened canvas while the lock targets the
  camera aspect (`normalizedCropRect(canvasAspect:targetAspect:)` —
  equal fractions preserve pixel aspect). Interactive crop overlay
  (move/resize handles, thirds grid, angle handle, aspect presets),
  straighten ±45°.
- **Export missing full-size JPEG 100%** → new seed preset; a quality
  floor of 1.0 is an exact single encode at quality 1.0, native size.
- Cull unchanged by request; Settings deferred.
