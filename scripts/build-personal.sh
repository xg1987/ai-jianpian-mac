#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/qa_workspace.py --check
app="build/一宸国学文化.app"
contents="$app/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$resources" build/AppIcon.iconset
sources=()
while IFS= read -r -d '' file; do sources+=("$file"); done < <(find Editroom -name '*.swift' -print0)
sdk="${SDKROOT:-$(xcrun --sdk macosx26.5 --show-sdk-path)}"
sdkflags=(-swift-version 5)
if [[ "$sdk" == *26*.sdk ]]; then sdkflags+=(-D PERSONAL_SDK26); fi
sdk27="$(xcrun --sdk macosx27.0 --show-sdk-path 2>/dev/null || xcrun --sdk macosx27 --show-sdk-path 2>/dev/null || xcrun --sdk macosx --show-sdk-path)"
xcrun swiftc -swift-version 5 -O -parse-as-library -D PERSONAL_VISION_TOOL \
  -target arm64-apple-macos27.0 -sdk "$sdk27" \
  Editroom/Engine/FrameKeywords.swift -o "$contents/MacOS/FrameKeywords"
codesign --force --sign - "$contents/MacOS/FrameKeywords"
SDKROOT="$sdk" ARCHS=arm64 scripts/build-waveform-decoder.sh "$contents/MacOS/WaveformDecoder"
SDKROOT="$sdk" scripts/build-tinyasr.sh "$resources/TinyASR"
scripts/prepare-sparkle.sh
frameworks="build/sparkle/Sparkle.xcframework/macos-arm64_x86_64"
mkdir -p "$contents/Frameworks"
ditto "$frameworks/Sparkle.framework" "$contents/Frameworks/Sparkle.framework"
cp build/sparkle/LICENSE "$resources/Sparkle-LICENSE.txt"
xcrun swiftc -F "$frameworks" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks "${sdkflags[@]}" -O -whole-module-optimization -num-threads 6 -parse-as-library \
  -target arm64-apple-macos14.0 -sdk "$sdk" -module-name Editroom \
  "${sources[@]}" -o "$contents/MacOS/Editroom"
ditto Editroom/Resources/zh-Hans.lproj "$resources/zh-Hans.lproj"
ditto Editroom/Resources/AudioLibrary "$resources/AudioLibrary"
cp Editroom/Resources/Base.mp4 Editroom/Resources/ClassroomGold.png "$resources/"
scripts/bundle-picture-runtime.sh "$resources/VisionRuntime"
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
import plistlib,re,sys
from pathlib import Path
info=plistlib.loads(Path('Info.plist').read_bytes())
settings=Path('Editroom.xcodeproj/project.pbxproj').read_text()
def project_setting(name):
    values=set(re.findall(r'^\s*' + name + r' = ([0-9.]+);', settings, re.MULTILINE))
    if len(values) != 1:
        raise ValueError(f'工程版本不一致 {name}')
    return values.pop()
info.update(CFBundleIdentifier='cn.yishangyuan.aijianpian.mac',CFBundleName='一宸国学文化',
            CFBundleDisplayName='一宸国学文化',CFBundleExecutable='Editroom',CFBundleIconFile='AppIcon',
            CFBundleShortVersionString=project_setting('MARKETING_VERSION'),CFBundleVersion=project_setting('CURRENT_PROJECT_VERSION'),LSMinimumSystemVersion='14.0',
            CFBundlePackageType='APPL',CFBundleDevelopmentRegion='zh-Hans',CFBundleLocalizations=['zh-Hans'],NSHighResolutionCapable=True,
            LSApplicationCategoryType='public.app-category.video')
Path(sys.argv[1]).write_bytes(plistlib.dumps(info,sort_keys=False))
PY
codesign --force --sign - "$contents/MacOS/ffmpeg"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
