#!/bin/bash
# Run with a copy of a captioned .room. Use --require-ai after it to test local Qwen.
set -euo pipefail
if [[ -z "${QA_SCRATCH:-}" ]]; then
    exec python3 "$(dirname "$0")/../../scripts/qa_workspace.py" bash "$0" "$@"
fi
cd "$(dirname "$0")/../.."
: "${1:?provide a captioned .room path}"
: "${REVIEW_OUTPUT:?set REVIEW_OUTPUT to a folder for panel snapshots}"
app=build/一宸国学文化.app
test -x "$app/Contents/MacOS/Editroom" || bash scripts/build-personal.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
copy="$tmp/Review.app"
ditto "$app" "$copy"
sources=()
while IFS= read -r -d '' file; do sources+=("$file"); done < <(find Editroom -name '*.swift' -print0)
xcrun --sdk macosx26.5 swiftc -F build/sparkle/Sparkle.xcframework/macos-arm64_x86_64 \
  -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -swift-version 5 -D PERSONAL_SDK26 -D AUDIENCE_UI_TEST -parse-as-library -target arm64-apple-macos14.0 \
  -module-name Editroom -whole-module-optimization -num-threads 6 -Onone \
  "${sources[@]}" Tests/AudienceReview/AudienceUITest.swift -o "$copy/Contents/MacOS/Editroom"
codesign -f -s - "$copy"
data="Library/Application Support/AIJianpianMac"
mkdir -p "$tmp/home/$data"
if test -d "$HOME/$data/Transcripts"; then
  cp -cR "$HOME/$data/Transcripts" "$tmp/home/$data/Transcripts"
fi
if [[ "${2:-}" == --require-ai ]]; then
  export OLLAMA_MODELS="${OLLAMA_MODELS:-$HOME/$data/CourseTopicModels}"
fi
env HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" "$copy/Contents/MacOS/Editroom" --selftest --audience-review "$@"
