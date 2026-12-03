#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
destination="$1"
work="${DERIVED_FILE_DIR:-$PWD/build}/WaveformDecoderBuild"
mkdir -p "$work/modules" "$(dirname "$destination")"
sdk="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
products=()
for architecture in ${ARCHS:-$(uname -m)}; do
  binary="$work/WaveformDecoder-$architecture"
  xcrun swiftc -swift-version 5 -O -parse-as-library -sdk "$sdk" -module-cache-path "$work/modules" \
    -target "$architecture-apple-macos${MACOSX_DEPLOYMENT_TARGET:-14.0}" \
    Editroom/Engine/Waveform.swift Editroom/Engine/StallGuard.swift Tools/WaveformDecoder.swift -o "$binary"
  products+=("$binary")
done
xcrun lipo -create "${products[@]}" -output "$destination"
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$destination"
