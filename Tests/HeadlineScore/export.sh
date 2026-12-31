#!/bin/bash
# Run from an Apple silicon build host with the usual Sparkle dependency installed.
set -euo pipefail
if [[ -z "${QA_SCRATCH:-}" ]]; then
    exec python3 "$(dirname "$0")/../../scripts/qa_workspace.py" bash "$0" "$@"
fi
cd "$(dirname "$0")/../.."
out=$(mktemp -d "$QA_SCRATCH/headline.XXXXXXXX")
# Keep reviewable results only when explicitly requested, outside the scratch area.
cp Editroom/Resources/{Base.mp4,ClassroomGold.png} "$out/"
ln -s "$PWD/Editroom/Resources/AudioLibrary" "$out/AudioLibrary"
sed '/^@main$/d' Editroom/App/EditroomApp.swift > "$out/EditroomApp.swift"
# Disable live playback and the spare audio renderer pool in this headless video fixture. No audio
# device or microphone is needed to render a silent video.
sed '/^    init() {$/,/^    }$/c\
    init() {}
' Editroom/Engine/AudioScrubber.swift > "$out/AudioScrubber.swift"
sed -E 's/static let sparePoolSize = [0-9]+/static let sparePoolSize = 0/' Editroom/Engine/AudioStream.swift > "$out/AudioStream.swift"
# NSImage asks the menu bar for display hints in the blank preview plate
# when running without a login session. Read the identical paper asset with
# ImageIO in this test only. The actual title renderer stays unchanged.
sed '/^    static let blankPlate: CIImage? = {$/,/^    }()$/c\
    static let blankPlate = Bundle.main.url(forResource:"ClassroomGold",withExtension:"png").flatMap { CIImage(contentsOf:$0) }
' Editroom/UI/CoverDesigner.swift > "$out/CoverDesigner.swift"
sources=()
while IFS= read -r -d '' file; do sources+=("$file"); done < <(find Editroom -name '*.swift' ! -name EditroomApp.swift ! -name AudioScrubber.swift ! -name AudioStream.swift ! -name CoverDesigner.swift -print0)
frameworks="${FRAMEWORKS:-$PWD/build/sparkle/Sparkle.xcframework/macos-arm64_x86_64}"
main=Tests/HeadlineScore/export.swift
if [[ "${1:-}" == "--timeline-tests" ]]; then main=Tests/ClassroomUpgrade/TimelineTests.swift; fi
xcrun swiftc -swift-version 5 -D PERSONAL_SDK26 -F "$frameworks" -framework Sparkle -Xlinker -rpath -Xlinker "$frameworks" \
    -whole-module-optimization -num-threads 4 -parse-as-library -module-name Editroom \
    -target arm64-apple-macos14.0 -sdk "$(xcrun --sdk macosx26.5 --show-sdk-path)" \
    "${sources[@]}" "$out/EditroomApp.swift" "$out/AudioScrubber.swift" "$out/AudioStream.swift" "$out/CoverDesigner.swift" "$main" -o "$out/Test"
if [[ "${1:-}" == "--timeline-tests" ]]; then
    mkdir -p "$out/home/Library/Application Support"
    HOME="$out/home" CFFIXED_USER_HOME="$out/home" "$out/Test" --selftest "$out"
    exit
fi
ffmpeg -loglevel error -f lavfi -i "testsrc2=size=640x360:rate=30:duration=3" -pix_fmt yuv420p "$out/clip.mp4"
mkdir -p "$out/home/Library/Application Support"
HOME="$out/home" CFFIXED_USER_HOME="$out/home" "$out/Test" "$out/clip.mp4" "$out"
# HEADLINE_PLATES_ONLY=1 isolates title composition from AVFoundation video decoding.
if [ "${HEADLINE_PLATES_ONLY:-0}" = 1 ]; then
    for label in provisional corrected; do
        ffmpeg -v error -y -loop 1 -framerate 30 -i "$out/$label.jpg" -i "$out/clip.mp4" \
            -filter_complex "[1:v]scale=720:668[pic];[0:v][pic]overlay=0:336:shortest=1" -t 2 -c:v libx264 -pix_fmt yuv420p "$out/$label.mp4"
    done
fi
for label in provisional corrected; do
    ffmpeg -v error -y -i "$out/$label.mp4" -vf "select='eq(n,0)+eq(n,30)',crop=iw:ih*0.2625:0:0,scale=450:-2,tile=2x1" -frames:v 1 "$out/$label-check.png"
done
if [[ -n "${QA_EXPORT_DIR:-}" ]]; then
    mkdir -p "$QA_EXPORT_DIR"
    results=$(mktemp -d "$QA_EXPORT_DIR/headline.XXXXXXXX")
    cp "$out"/{provisional,corrected}.{jpg,mp4} "$out"/*-check.png "$results/"
    echo "Test outputs: $results"
fi
