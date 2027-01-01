#!/bin/bash
# Screenshot tour: one capture per workflow section, for README/docs.
# Usage: scripts/screenshot-tour.sh <PHOTO.app path> <output directory>
#
# Generates a synthetic demo library, launches PHOTO once per section
# (PHOTO_INITIAL_SECTION + PHOTO_DEMO_SEED env vars, see AppState), and
# captures the front window. Individual capture failures are non-fatal.
set -uo pipefail

APP="${1:?usage: screenshot-tour.sh <PHOTO.app path> <output dir>}"
OUTDIR="${2:?usage: screenshot-tour.sh <PHOTO.app path> <output dir>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$OUTDIR"

DEMO_ROOT="$(mktemp -d)"
DEMO_PHOTOS="$DEMO_ROOT/photos"
echo "Generating demo photos in $DEMO_PHOTOS"
if ! xcrun swift "$ROOT/scripts/make-demo-photos.swift" "$DEMO_PHOTOS"; then
  echo "error: demo photo generation failed" >&2
  exit 1
fi

launchctl setenv PHOTO_DEMO_SEED 1
launchctl setenv PHOTO_DEMO_PHOTOS "$DEMO_PHOTOS"

cleanup_app() {
  local pid="$1"
  [[ -n "$pid" ]] || return 0
  kill "$pid" 2>/dev/null || true
  for _ in $(seq 1 5); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  kill -9 "$pid" 2>/dev/null || true
}

capture() {
  local section="$1" delay="$2"
  launchctl setenv PHOTO_INITIAL_SECTION "$section"
  open -n "$APP" >/dev/null 2>&1 || true
  local pid=""
  for _ in $(seq 1 30); do
    pid="$(pgrep -x PHOTO | head -1 || true)"
    [[ -n "$pid" ]] && break
    sleep 1
  done
  if [[ -z "$pid" ]]; then
    echo "capture $section: PHOTO did not start" >&2
    return 1
  fi
  sleep "$delay"
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "capture $section: PHOTO exited early" >&2
    cleanup_app "$pid"
    return 1
  fi

  local out="$OUTDIR/$section.png"
  local ok=1
  local bounds
  bounds="$(osascript -e 'tell application "System Events" to tell process "PHOTO" to get {position, size} of window 1' 2>/dev/null || true)"
  if [[ "$bounds" =~ ^[0-9]+,\ [0-9]+,\ [0-9]+,\ [0-9]+$ ]]; then
    local rect="${bounds// /}"
    if screencapture -x -R"$rect" "$out" 2>/dev/null; then ok=0; fi
  fi
  if [[ $ok -ne 0 ]]; then
    screencapture -x "$out" 2>/dev/null && ok=0
  fi
  cleanup_app "$pid"

  if [[ $ok -eq 0 && -s "$out" ]]; then
    sips -Z 1400 "$out" >/dev/null 2>&1 || true
    echo "capture $section: $out ($(stat -f%z "$out" 2>/dev/null || echo '?') bytes)"
    return 0
  fi
  echo "capture $section: FAILED" >&2
  return 1
}

# First launch also seeds the demo catalog, so give it longer.
capture ingest 10 || true
for section in browse cull refine metadata export settings; do
  capture "$section" 5 || true
done

launchctl unsetenv PHOTO_INITIAL_SECTION || true
launchctl unsetenv PHOTO_DEMO_SEED || true
launchctl unsetenv PHOTO_DEMO_PHOTOS || true
rm -rf "$DEMO_ROOT"

ls -la "$OUTDIR" || true
[[ -s "$OUTDIR/browse.png" ]]
