#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cpu="${TEST_ARCH:-$(uname -m)}"
app="${AUDIO_CAPTURE_APP:-$PWD/build/Audio Capture.app}"
if [[ -z "${AUDIO_CAPTURE_APP:-}" && ! -d "$app" ]]; then app="$PWD/../Audio Capture.app"; fi
xcrun swiftc -swift-version 5 -O -parse-as-library -target "$cpu-apple-macosx15.0" \
  -module-cache-path "${SWIFT_MODULECACHE_PATH:-$stage/cache}" Sources/{AudioSources,WaveWriter,WaveTrimmer,Export}.swift Tests/Smoke.swift -o "$stage/smoke"
if [[ -n "${1:-}" ]]; then
  "$stage/smoke" "$1" "$app"
else
  "$stage/smoke" "$stage" "$app"
fi

