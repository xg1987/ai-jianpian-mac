#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

bash scripts/build-personal.sh
python3 scripts/stage-personal-update.py

plist="build/一宸国学文化.app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$plist")
build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$plist")
tag="v$version"
updates="$HOME/Library/Application Support/AIJianpianMac/Updates"
archive="$updates/AIJianpian-$build.zip"
appcast="$updates/appcast.xml"

if ! git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
  git tag "$tag"
fi
git push origin main "$tag"
gh release create "$tag" "$archive" "$appcast" --repo xg1987/ai-jianpian-mac --title "一宸国学文化 $version ($build)" --notes "${RELEASE_NOTES:-$version ($build)}"
