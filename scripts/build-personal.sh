#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="build/AI剪片 Mac.app"
contents="$app/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$resources" build/AppIcon.iconset
sources=()
while IFS= read -r -d '' file; do sources+=("$file"); done < <(find Editroom -name '*.swift' -print0)
sdk="${SDKROOT:-$(xcrun --sdk macosx26.5 --show-sdk-path 2>/dev/null || xcrun --show-sdk-path)}"
sdkflags=()
if [[ "$sdk" == *26*.sdk ]]; then sdkflags+=(-D PERSONAL_SDK26); fi
xcrun swiftc "${sdkflags[@]}" -swift-version 5 -O -whole-module-optimization -num-threads 6 -parse-as-library \
  -target arm64-apple-macos14.0 -sdk "$sdk" -module-name Editroom \
  "${sources[@]}" -o "$contents/MacOS/Editroom"
cp Editroom/Resources/Base.mp4 "$resources/"
cp LICENSE "$resources/Editroom-LICENSE.txt"
cp Vendor/ffmpeg/README.md "$resources/FFmpeg-NOTICE.md"
cp scripts/build-ffmpeg.sh "$resources/"
cp Vendor/ffmpeg/ffmpeg "$contents/MacOS/"
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    dest="icon_${size}x${size}"
    if [[ "$scale" == 2 ]]; then dest+="@2x"; fi
    cp "Editroom/Assets.xcassets/AppIcon.appiconset/icon_${size}x${size}@${scale}x.png" "build/AppIcon.iconset/$dest.png"
  done
done
iconutil -c icns build/AppIcon.iconset -o "$resources/AppIcon.icns"
python3 - "$contents/Info.plist" <<'PY'
import plistlib,sys
from pathlib import Path
info=plistlib.loads(Path('Info.plist').read_bytes())
info.update(CFBundleIdentifier='cn.yishangyuan.aijianpian.mac',CFBundleName='AI剪片 Mac',
            CFBundleDisplayName='AI剪片 Mac',CFBundleExecutable='Editroom',CFBundleIconFile='AppIcon',
            CFBundleShortVersionString='0.1.0',CFBundleVersion='1',LSMinimumSystemVersion='14.0',
            CFBundlePackageType='APPL',CFBundleDevelopmentRegion='en',NSHighResolutionCapable=True,
            LSApplicationCategoryType='public.app-category.video')
Path(sys.argv[1]).write_bytes(plistlib.dumps(info,sort_keys=False))
PY
codesign --force --sign - "$contents/MacOS/ffmpeg"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
