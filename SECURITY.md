# Security Policy

## Supported versions

| Version | Supported |
|---|---|
| 1.1.x | ✅ |
| 1.0.x | Security fixes only, at maintainer discretion |
| < 1.0 | ❌ |

PHOTO is developed by a single maintainer as a personal-use tool. Security
fixes land in the next release; there is no long-term support branch.

## Reporting a vulnerability

Please report vulnerabilities **privately** via GitHub's Private Vulnerability
Reporting:

<https://github.com/Ennouriii/PHOTO/security/advisories/new>

Alternatively, open the repository's **Security** tab and choose
*Report a vulnerability*. Please do not open a public issue for anything
security-relevant.

Useful reports include: PHOTO version, macOS version, exact reproduction steps,
and the impact you observed. Reports about anything that could cause an
**original photo to be modified, overwritten, or lost** — or metadata to be
silently dropped — are the highest priority for this project.

As a one-maintainer project, please allow up to a week for an acknowledgement.
Confirmed issues will be fixed and credited in the release notes (public credit
only with your permission).

## Scope and threat model

PHOTO is a local, offline-first desktop app: no accounts, no cloud sync, no
telemetry, no network services. The security properties that matter are
therefore about **data integrity**, not remote attackers:

- originals are never modified except by deliberate, verified metadata writes
  (backup → temp → verify → replace) or SHA-256-verified copy-ingest;
- the SQLite catalog is the only state the app trusts from disk — malformed
  catalogs, sidecars, or image files must never crash it into corrupting data;
- exports are re-read and verified after writing.

Findings that require an attacker who already has full control of the Mac
(and thus the user's files) are generally out of scope, as are issues in
macOS itself. Physical-access attacks against unlocked sessions are likewise
out of scope.

## Maintainer note

Private vulnerability reporting must stay enabled in
**Settings → Security → Private vulnerability reporting** for the link above
to work. If it ever 404s, re-enable it before anything else.
