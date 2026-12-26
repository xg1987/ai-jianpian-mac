#!/bin/bash
# Build a separate test application using the packaged resources. No project is opened here.
set -euo pipefail
cd "$(dirname "$0")/../.."
out="${1:?Specify an empty temporary output directory}"
src="${EDITROOM_APP:-/Applications/一宸国学文化.app}"
app="$out/Review.app"
mkdir -p "$out"
if [[ ! -d "$app" ]]; then
    ditto "$src" "$app"
    plutil -replace CFBundleIdentifier -string cn.yishangyuan.qa.director "$app/Contents/Info.plist"
fi
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == cn.yishangyuan.qa.director ]]
sed '/^@main$/d' Editroom/App/EditroomApp.swift > "$out/EditroomApp.swift"
# Disable live playback and the spare audio renderer pool in this headless video fixture. No audio
# device or microphone is needed to render the fixture.
sed '/^    init() {$/,/^    }$/c\
    init() {}
' Editroom/Engine/AudioScrubber.swift > "$out/AudioScrubber.swift"
sed -E 's/static let sparePoolSize = [0-9]+/static let sparePoolSize = 0/' Editroom/Engine/AudioStream.swift > "$out/AudioStream.swift"
# NSImage asks the menu bar for display hints in the blank preview plate
# when running without a login session. Read the identical paper asset with
# ImageIO in this test only. The actual title renderer stays unchanged.
sed '/^    static let blankPlate: CIImage? = {$/,/^    }()$/c\
    static let blankPlate = Bundle.main.url(forResource:"ClassroomGold",withExtension:"png").flatMap { CIImage(contentsOf:$0) }
' Editroom/UI/CoverDesigner.swift | sed 's/let sourceSpace = image.cgImage(forProposedRect: nil, context: nil, hints: nil)?.colorSpace/let sourceSpace = (image.representations.first as? NSBitmapImageRep)?.cgImage?.colorSpace/' > "$out/CoverDesigner.swift"
tests=(Tests/ClassroomDirector/Tests.swift Tests/CloudAudio/Client.swift)
if [[ "${2:-}" == "--work" ]]; then
    tests=(Tests/ClassroomDirector/{WorkPlans,FrameGrid,Ordering,QueueRecovery}.swift)
fi
files=()
while IFS= read -r -d '' path; do files+=("$path"); done < <(find Editroom -name '*.swift' ! -name EditroomApp.swift ! -name AudioScrubber.swift ! -name AudioStream.swift ! -name CoverDesigner.swift -print0)
xcrun swiftc -swift-version 5 -D PERSONAL_SDK26 -F "$app/Contents/Frameworks" -framework Sparkle \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks -whole-module-optimization -num-threads 6 \
    -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$out/modules}" -parse-as-library -target arm64-apple-macos14.0 -sdk "$(xcrun --sdk macosx26.5 --show-sdk-path)" \
    -module-name Editroom "${files[@]}" "$out/EditroomApp.swift" "$out/AudioScrubber.swift" "$out/AudioStream.swift" "$out/CoverDesigner.swift" "${tests[@]}" -o "$app/Contents/MacOS/Editroom"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
mkdir -p "$out/home"
for fixture in repeat-only multiple; do
    cp Tests/ClassroomDirector/recorded-assistant.py "$out/$fixture"
    chmod 700 "$out/$fixture"
done
export HOME="$out/home" CFFIXED_USER_HOME="$out/home"
if [[ "${2:-}" == "--work" ]]; then
    "$app/Contents/MacOS/Editroom" --selftest
    exit 0
fi
"$app/Contents/MacOS/Editroom" --selftest --cli "$out/repeat-only" --single
"$app/Contents/MacOS/Editroom" --selftest --cli "$out/multiple"
