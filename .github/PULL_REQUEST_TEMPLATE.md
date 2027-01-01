## Summary

<!-- What changes, and why. Link the issue it addresses. -->

## Testing

- [ ] CI is green (Rust tests + Swift suite + DMG packaging)
- [ ] New/changed behaviour has test coverage (cite the test)
- [ ] Benchmark impact checked (if performance-sensitive; see docs/14)

## Integrity checklist

- [ ] No path modifies an original silently (atomic write or catalog-only)
- [ ] Unknown EXIF/IPTC/XMP fields are preserved through the change
- [ ] Browsing still never full-decodes RAW
- [ ] Offline volumes remain usable; queued writes are never dropped
- [ ] No new dependencies — or the licence/maintenance evaluation is linked (`docs/08`)
- [ ] Docs updated (`README.md` / `docs/`) if behaviour changed
- [ ] No photographs or private metadata added to the repository

## Screenshots

<!-- For UI changes. Section screenshots refresh automatically via
     screenshots.yml; attach before/after here when the change is visual. -->
