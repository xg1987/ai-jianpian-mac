#!/bin/bash
# Offline, pinned build. Run scripts/prepare-tinyasr.sh once to fetch the source and language pack.
set -euo pipefail
cd "$(dirname "$0")/.."
target="${1:?destination TinyASR resource directory required}"
cache="${TINYASR_CACHE:-$PWD/build/tinyasr}"
tools="$PWD/Tools/TinyASR"
rev=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
test "$(git -C "$cache/upstream" rev-parse "$rev^{commit}")" = "$rev"
test -f "$cache/Silero-LICENSE"
work=$(mktemp -d "${TMPDIR:-/tmp}/tinybuild.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export GIT_NO_LAZY_FETCH=1
mkdir -p "$work"/{src,include,models}
for dir in src include; do
  git -C "$cache/upstream" archive "$rev:$dir" | tar -x -C "$work/$dir"
done
for name in Cargo.toml LICENSE models/{zh.tzf.gz,silero_vad.onnx.gz}; do
  git -C "$cache/upstream" show "$rev:$name" > "$work/$name"
done
cp "$cache/Silero-LICENSE" "$work/"
(
 cd "$work"
 shasum -a 256 -c <<'EOF'
4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13  models/silero_vad.onnx.gz
5c381dab6ed388ac485c957835e3fe0d67edaebf00c98163b0666dabab478eea  models/zh.tzf.gz
2e63e9a38b6e8fc0c7bc37ce174caca1862870856c6daf5697cfb785e925520b  Silero-LICENSE
EOF
 patch -s -p1 < "$tools/han.patch"
 cat "$tools/phrases.rs" >>src/ffi.rs
 export MACOSX_DEPLOYMENT_TARGET=14.0
 cargo build --target aarch64-apple-darwin --offline --release --features c-api
 xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
   -sdk "${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" -import-objc-header "$tools/Bridge.h" -I "$work/include" \
   "$tools/Transcribe.swift" target/aarch64-apple-darwin/release/libtinyasr.a -o tinyasr-cli
 codesign -f -s - tinyasr-cli
 gzip -dc models/zh.tzf.gz > zh.tzf
 gzip -dc models/silero_vad.onnx.gz > silero_vad.onnx
)
mkdir -p "$target"
install -m 755 "$work/tinyasr-cli" "$target"
install -m 644 "$work"/{zh.tzf,silero_vad.onnx,LICENSE,Silero-LICENSE} "$tools/NOTICE.txt" "$target"
