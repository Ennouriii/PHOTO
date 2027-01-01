#!/bin/bash
# Headless launch smoke test for the macOS 15 GitHub runner.
# Usage: scripts/ci-screenshot.sh <PHOTO.app path> <output PNG path>
set -euo pipefail

APP="${1:?usage: ci-screenshot.sh <PHOTO.app path> <output PNG path>}"
OUTPUT="${2:?usage: ci-screenshot.sh <PHOTO.app path> <output PNG path>}"

mkdir -p "$(dirname "$OUTPUT")"

echo "Launching $APP"
open -n "$APP"

PID=""
for _ in $(seq 1 30); do
    PID="$(pgrep -x PHOTO | head -1 || true)"
    [[ -n "$PID" ]] && break
    sleep 1
done

if [[ -z "$PID" ]]; then
    echo "error: PHOTO process did not start" >&2
    ls -la "$APP/Contents/MacOS" >&2 || true
    exit 1
fi

# Give SwiftUI/AppKit a deterministic opportunity to finish first draw.
sleep 3
if ! kill -0 "$PID" 2>/dev/null; then
    echo "error: PHOTO exited before screenshot capture" >&2
    exit 1
fi

screencapture -x "$OUTPUT"
[[ -s "$OUTPUT" ]] || { echo "error: screenshot is empty: $OUTPUT" >&2; exit 1; }

echo "PHOTO pid=$PID screenshot=$OUTPUT"
kill "$PID" 2>/dev/null || true
for _ in $(seq 1 10); do
    kill -0 "$PID" 2>/dev/null || break
    sleep 1
done
kill -9 "$PID" 2>/dev/null || true
