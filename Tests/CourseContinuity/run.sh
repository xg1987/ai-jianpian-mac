#!/bin/bash
# macOS, Apple Silicon. An installed personal build supplies only resources and frameworks.
set -euo pipefail
if [[ -z "${QA_SCRATCH:-}" ]]; then
    exec python3 "$(dirname "$0")/../../scripts/qa_workspace.py" bash "$0" "$@"
fi
root="$(cd "$(dirname "$0")/../.." && pwd)"
sourceApp="${EDITROOM_APP:-$HOME/Applications/一宸国学文化.app}"
if ! test -d "$sourceApp"; then sourceApp="$root/build/一宸国学文化.app"; fi
test -d "$sourceApp/Contents/Frameworks/Sparkle.framework" || { echo 'Set EDITROOM_APP to a built app with Sparkle.' >&2; exit 1; }
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
app="$d/Review.app"
ditto "$sourceApp" "$app"
plutil -replace CFBundleIdentifier -string cn.yishangyuan.qa.continuity "$app/Contents/Info.plist"
sources=()
while IFS= read -r -d '' file; do sources+=("$file"); done < <(find "$root/Editroom" -name '*.swift' -print0)
sdk="${SDKROOT:-$(xcrun --sdk macosx26.5 --show-sdk-path)}"
flags=(-swift-version 5 -D CONTINUITY_TEST)
if [[ "$sdk" == *26*.sdk ]]; then flags+=(-D PERSONAL_SDK26); fi
bin="$app/Contents/MacOS/Editroom"
xcrun swiftc -sdk "$sdk" -F "$app/Contents/Frameworks" -framework Sparkle \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks "${flags[@]}" -parse-as-library \
    -target arm64-apple-macos14.0 -module-name Editroom -whole-module-optimization -num-threads 6 -Onone \
    "${sources[@]}" "$root/Tests/CourseContinuity/Tests.swift" -o "$bin"
codesign -f -s - "$app"
codesign --verify --deep --strict "$app"
cache="Library/Application Support/AIJianpianMac/Transcripts"
mkdir -p "$d/home/$cache"
if [[ " $* " == *" finish "* || " $* " == *" ui "* ]]; then
    if [[ -d "$HOME/$cache" ]]; then ditto "$HOME/$cache" "$d/home/$cache"; fi
fi
if [[ $# -eq 0 ]]; then set -- unit; fi
HOME="$d/home" CFFIXED_USER_HOME="$d/home" "$bin" --selftest --continuity "$@"
