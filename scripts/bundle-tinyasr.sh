#!/bin/bash
# Copy only approved, prebuilt files into Xcode's sandboxed target.
set -euo pipefail
src="${1:?TinyASR build directory required}"
dst="${2:?TinyASR resource directory required}"
if ! test -x "$src/tinyasr-cli"; then
  echo 'error: Run scripts/prepare-tinyasr.sh and scripts/build-tinyasr.sh build/TinyASR first.' >&2
  exit 1
fi
(
  cd "$src"
  shasum -a 256 -c <<'EOF'
77e634e6b16298862169df056b9f279dc9d4fd13f982eccc4f690c86a35e1bdd  zh.tzf
f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31  silero_vad.onnx
EOF
)
mkdir -p "$dst"
install -m 755 "$src/tinyasr-cli" "$dst"
install -m 644 "$src"/{zh.tzf,silero_vad.onnx,LICENSE,Silero-LICENSE,NOTICE.txt} "$dst"
