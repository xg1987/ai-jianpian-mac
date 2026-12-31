#!/bin/bash
# Build a separate test application using the packaged resources. No project is opened here.
set -euo pipefail
if [[ -z "${QA_SCRATCH:-}" ]]; then
    exec python3 "$(dirname "$0")/../../scripts/qa_workspace.py" bash "$0" "$@"
fi
# Legacy output argument now keeps only a small text log. Use --then for
# another fixture needing the executable before the workspace is reclaimed.
if [[ $# -gt 0 && $1 != --* ]]; then
    mkdir -p "$1"
    log=$(mktemp "$1/regression.XXXXXXXX")
    exec > >(tee "$log") 2>&1
    shift
fi
cd "$(dirname "$0")/../.."
mode=default
if [[ "${1:-}" == --work ]]; then mode=work; shift; fi
if [[ $# -gt 0 && ( "$1" != --then || $# -lt 2 ) ]]; then
    echo 'Usage: build.sh [log-dir] [--work] [--then command ...]' >&2
    exit 2
fi
out=$(mktemp -d "$QA_SCRATCH/director.XXXXXXXX")
src="${EDITROOM_APP:-/Applications/一宸国学文化.app}"
app="$out/Review.app"
ditto "$src" "$app"
plutil -replace CFBundleIdentifier -string cn.yishangyuan.qa.director "$app/Contents/Info.plist"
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
if [[ "$mode" == work ]]; then
    tests=(Tests/ClassroomDirector/{WorkPlans,FrameGrid,Ordering,QueueRecovery}.swift)
fi
files=()
while IFS= read -r -d '' path; do files+=("$path"); done < <(find Editroom -name '*.swift' ! -name EditroomApp.swift ! -name AudioScrubber.swift ! -name AudioStream.swift ! -name CoverDesigner.swift -print0)
xcrun swiftc -swift-version 5 -D PERSONAL_SDK26 -D EDITROOM_QA -F "$app/Contents/Frameworks" -framework Sparkle \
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
if [[ "$mode" == work ]]; then
    "$app/Contents/MacOS/Editroom" --selftest
else
    "$app/Contents/MacOS/Editroom" --selftest --cli "$out/repeat-only" --single
    "$app/Contents/MacOS/Editroom" --selftest --cli "$out/multiple"
fi
if [[ $# -gt 0 ]]; then
    shift
    "$@" "$app/Contents/MacOS/Editroom"
fi
