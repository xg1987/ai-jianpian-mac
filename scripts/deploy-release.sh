#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

commit=$(git rev-parse HEAD)
check_checkout() {
  if [[ -n "$(git status --porcelain --untracked-files=normal)" || "$(git rev-parse HEAD)" != "$commit" ]]; then
    echo "请先提交改动，确认构建期间源码和提交没有变化。" >&2
    exit 1
  fi
}
check_checkout
git fetch origin refs/heads/main
if ! git merge-base --is-ancestor FETCH_HEAD "$commit"; then
  echo "当前代码缺少远端 main 的提交，请先同步。" >&2
  exit 1
fi
bash scripts/build-personal.sh
check_checkout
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
if [[ "$(git rev-parse "$tag^{commit}")" != "$commit" ]]; then
  echo "已有版本标签指向其他提交，停止发布。" >&2
  exit 1
fi
check_checkout
git push --atomic origin "$commit:refs/heads/main" "refs/tags/$tag"
gh release create "$tag" --verify-tag --target "$commit" "$archive" "$appcast" --repo xg1987/ai-jianpian-mac --title "一宸国学文化 $version ($build)" --notes "${RELEASE_NOTES:-$version ($build)}"
