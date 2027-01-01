# 15 — LibRaw vs Apple RAW engine evaluation (v1.1 §1)

*Status: evaluation complete; decision = keep Apple engine for v1.1.
LibRaw adapter remains deferred behind `RefineService.rawImage()`
(decision D-RAW-1, gated at M2 in v1.0 — not yet passed).*

## Question

Should PHOTO demosaic/decode RAW itself with LibRaw instead of Apple's
`CIRAWFilter` (ImageIO), particularly for Fujifilm RAF (X-H2S / X-T2,
uncompressed and lossless-compressed variants)?

## Licensing findings

- LibRaw is dual-licensed **LGPL-2.1-or-later OR CDDL-1.0**; the CDDL
  choice is the practical one for a permissive app licence (MIT here).
  Sources: LibRaw `COPYRIGHT`, libraw.org.
- dcraw-derived code is included under LibRaw's own terms; DCB/FBDD
  demosaic and X3F pieces are BSD-style; Adobe DNG SDK pieces are MIT.
  The old dcraw "RESTRICTED" licence is **excluded** from LibRaw.
- **GPL demosaic packs are a hard no**: `LibRaw-demosaic-pack-GPL2/GPL3`
  would contaminate a linked binary. If LibRaw is ever adopted, only
  the built-in (non-GPL) demosaic path may be linked.
- Alternatives checked in v1.0 research: Exiv2 is GPL-2.0-or-later
  (rejected for embedding); ExifTool is Artistic/GPL Perl (usable as a
  development oracle only, not embedded).

## Fujifilm RAF coverage

- LibRaw has supported Fujifilm's lossless RAF compression since 2016
  (adaptive differential compression, 8 vertical stripes on X-T2);
  current LibRaw 0.22.x supports X-H2S including the pre-1.03 firmware
  bad-metadata fix, plus X-T5/H2-class bodies.
- **Lossy-compressed RAF is unsupported by LibRaw** (and listed
  unsupported by darktable), while macOS's built-in RAW support opened
  lossy files in independent testing (Dec 2026, macOS 27.2.1: X-H2S
  3/3, X-T2/X-T20/X-Pro2/X-H1/X100F 10/10 across uncompressed and
  lossless variants).
- Apple side: `CIRAWFilter` + ImageIO is the system path PHOTO already
  uses in Refine only (Browse never decodes RAW). WWDC26 announced
  RAW 9 (macOS 27) Neural Engine demosaic/denoise, opt-in per decoder
  version — beyond the current macOS 15.5 CI SDK, and a reason to
  re-evaluate when the deployment target moves.

## Output parity — what remains unverified

The directive requires measured comparison before any replacement:
white balance, exposure, highlights/shadows recovery, colour rendition,
and embedded-preview vs full-resolution consistency, on the owner's real
X-H2S and X-T2 files (both compression variants). Those files are not in
CI and must not be committed; the fixture mechanism
(`scripts/fetch-fixtures.sh`, docs/13 §9) exists to fetch licensed
samples for exactly this test on the owner's machine.

**Gate (unchanged from D-RAW-1):** LibRaw is adopted only if, on the
owner's RAF corpus, it shows a *measurable* improvement over Apple
(e.g. opens a variant Apple cannot, or materially better highlight
recovery) with no licence contamination and acceptable output parity.
"Works on my samples" is not sufficient to replace a working path.

## Decision for v1.1

1. Keep `CIRAWFilter` as the only RAW decode path (Refine only).
2. Keep the adapter boundary at `RefineService.rawImage()` so a future
   LibRaw implementation slots in without touching callers.
3. CI probe (`build.yml`, "LibRaw availability probe") reports whether
   a LibRaw toolchain exists on the runner — informational only; it
   never blocks the build. (On macos-15 runners it is absent, as
   expected.)
4. Revisit when: (a) the owner supplies X-H2S/X-T2 RAF samples through
   the fixture mechanism and a parity harness exists, or (b) macOS RAW 9
   reaches the supported deployment target and its quality can be
   compared on the same corpus.

## Corpus update — 2027‑01‑01 (samples received)

The owner's three X-H2S RAFs (`DSCF6374–6376.RAF`, lossless-compressed,
firmware 7.30) are now in the local fixture directory; see
`docs/fixtures/xh2s-raf.md` for hashes and structural evidence, and
`scripts/probe-raf.py` to reproduce it. Findings so far:

- Embedded 4416×2944 preview + clean EXIF in every file ⇒ the
  browse/cull (preview-only) path needs no sensor decode and no LibRaw.
- Fixture-gated tests (`testRealXHSRAF...` in `PHOTOTests`) now measure
  the remaining unknowns on a Mac that has the files: CIRAWFilter
  selector/output behaviour, full-decode render, adjustment response,
  and the sidecar round-trip with the original's hash unchanged.

**Gate status:** sample blocker removed; macOS decode measurement is
the only outstanding evidence. D-RAW-1 (Apple engine primary, LibRaw
behind the `RefineService.rawImage()` boundary) **stands** until that
measurement shows Apple failing on this corpus or LibRaw winning
measurably. A lossy-compressed RAF sample would still be valuable —
it is the one variant LibRaw cannot open at all.

## References

- https://github.com/LibRaw/LibRaw/blob/master/COPYRIGHT
- https://www.libraw.org/
- https://hashitosystem.com/en/blog/raw-format-licences/ (2026-07-20 check)
- https://capnfabs.net/posts/fuji-raf-compression-algorithm/
- https://revelraw.com/blog/best-photo-editing-software-fujifilm-raf.html (2026-12-10)
- LibRaw Changelog (0.22.x: X-H2S support incl. firmware metadata fix)
- WWDC26 session 305 (RAW 9 / Neural Engine demosaic)
