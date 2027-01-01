#!/usr/bin/env bash
# fetch-fixtures.sh — downloads licensed RAW/JPEG test fixtures listed in a
# manifest JSON into a directory OUTSIDE the repository, verifying SHA-256
# hashes after download. Fixtures are development-only regression assets
# (v1.1 §9): they are never committed to Git, never bundled in the app,
# and are fetched selectively by milestone.
#
# Usage:
#   scripts/fetch-fixtures.sh [manifest.json] [id1,id2,...]
#
# Environment:
#   PHOTO_FIXTURES_DIR   Destination directory (default: ~/PHOTO-fixtures)
#
# Manifest entries must provide: id, source_url, sha256 (real hash), bytes>0.
# Placeholder entries (docs/fixtures/manifest.example.json) are skipped with
# a warning so the example never downloads anything by accident.
set -euo pipefail

MANIFEST="${1:-docs/fixtures/manifest.example.json}"
ONLY_IDS="${2:-}"
DEST="${PHOTO_FIXTURES_DIR:-$HOME/PHOTO-fixtures}"
mkdir -p "$DEST"

command -v python3 >/dev/null 2>&1 || { echo "python3 is required" >&2; exit 1; }
command -v shasum  >/dev/null 2>&1 || { echo "shasum is required" >&2; exit 1; }
command -v curl    >/dev/null 2>&1 || { echo "curl is required" >&2; exit 1; }

echo "Manifest : $MANIFEST"
[[ -n "$ONLY_IDS" ]] && echo "Only     : $ONLY_IDS"
echo "Target   : $DEST"
echo

# Emit "id<TAB>url<TAB>sha256" rows (skips are reported on stderr).
rows="$(python3 - "$MANIFEST" "$ONLY_IDS" <<'PY'
import json, sys

with open(sys.argv[1], encoding="utf-8") as fh:
    manifest = json.load(fh)
only = {s.strip() for s in sys.argv[2].split(",") if s.strip()}

for fx in manifest.get("fixtures", []):
    fid = fx.get("id", "?")
    url = fx.get("source_url", "")
    sha = fx.get("sha256", "")
    if only and fid not in only:
        continue
    if not url or url.endswith("EXAMPLE-PLACEHOLDER") or sha.startswith("REPLACE_WITH") or int(fx.get("bytes", 0) or 0) == 0:
        print(f"SKIP {fid}: placeholder entry — add a verified URL, licence and SHA-256 first", file=sys.stderr)
        continue
    print(f"{fid}\t{url}\t{sha}")
PY
)"

if [[ -z "$rows" ]]; then
  echo "Nothing to download."
  exit 0
fi

while IFS=$'\t' read -r id url sha; do
  [[ -z "$id" ]] && continue
  fname="$(basename "$url")"
  out="$DEST/$fname"
  if [[ -f "$out" ]] && [[ "$(shasum -a 256 "$out" | awk '{print $1}')" == "$sha" ]]; then
    echo "cached   $id -> $out"
    continue
  fi
  echo "download $id"
  tmp="$out.tmp"
  curl -L --fail --show-error -o "$tmp" "$url"
  actual="$(shasum -a 256 "$tmp" | awk '{print $1}')"
  if [[ "$actual" != "$sha" ]]; then
    echo "CHECKSUM MISMATCH for $id: expected $sha, got $actual" >&2
    rm -f "$tmp"
    exit 1
  fi
  mv "$tmp" "$out"
  echo "verified $id -> $out"
done <<< "$rows"

echo
echo "Fixtures ready in: $DEST"
echo "Keep them out of Git: the path is outside the repo by default and .gitignore covers in-repo copies."
