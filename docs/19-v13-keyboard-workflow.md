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

## Remaining phases (unchanged acceptance criteria)

- **P1 Refine live pipeline:** drive `RefineService` from draft
  changes (debounced, GPU `CIContext`, no JPEG round-trip), reorder
  controls to White Balance → Light → Colour → Detail, remove the
  Brightness slider (schema v2 tolerant decode), add Highlights,
  Shadows, Whites, Blacks. Preview/export parity via the one render
  path.
- **P2 Geometry:** normalized crop rect + straighten angle in the
  adjustments record, original-aspect lock by default, crop applied
  last in-pipeline.
- **P3 IPTC metadata:** extend `PhotoMetadata` (optional fields for
  JSON compatibility) with IPTC Core/Extension coverage —
  DescriptionWriter, Instructions, Creator job title/contact,
  Copyright Owner/UsageTerms/WebStatement, LocationShown fields,
  IntellectualGenre, PersonInImage, organizations, DateCreated,
  CreditLine, Source, ImageSupplier, JobId, transmission reference,
  Model/PropertyReleaseStatus — mapped through the existing
  DOM-surgery writer so unknown fields survive; collapsible
  sections UI with Expand/Collapse All; batch applies non-empty
  patch fields only.
- **P4 Real-RAF gate:** samples received (see above); the open item
  is the on-Mac CIRAWFilter measurement via the fixture-gated tests.
  A lossy-compressed RAF sample is still wanted (LibRaw cannot open
  that variant at all). Synthetic RAF fixtures cannot close this.
