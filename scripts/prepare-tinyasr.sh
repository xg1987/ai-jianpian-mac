#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cache="${TINYASR_CACHE:-$PWD/build/tinyasr}"
rev=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
mkdir -p "$cache"
if [[ ! -d "$cache/upstream" ]]; then
  git init -q "$cache/upstream"
  git -C "$cache/upstream" remote add origin https://github.com/dkaraush/tinyasr.git
fi
git -C "$cache/upstream" config remote.origin.promisor true
git -C "$cache/upstream" config remote.origin.partialclonefilter blob:none
git -C "$cache/upstream" fetch --depth 1 --filter=blob:none origin "$rev"
git -C "$cache/upstream" checkout "$rev" -- src include Cargo.toml LICENSE models/{zh.tzf.gz,silero_vad.onnx.gz}
curl --retry 2 -fsSL https://raw.githubusercontent.com/snakers4/silero-vad/master/LICENSE -o "$cache/Silero-LICENSE"
