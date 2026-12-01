#!/bin/bash
# Install the pinned, compatible vision model into the editor's private store.
set -euo pipefail
files="$(cd "$(dirname "$0")" && pwd)"
store="$1"
manifest="$store/manifests/registry.ollama.ai/library/gemma4/e4b"
mkdir -p "$store/blobs" "$(dirname "$manifest")"
if cmp -s "$manifest" "$files/manifest.json"; then
    complete=true
    while read -r digest bytes; do
        size=$(stat -f %z "$store/blobs/sha256-$digest" 2>/dev/null || true)
        if [[ "$size" != "$bytes" ]]; then complete=false; break; fi
    done < "$files/blobs.txt"
    if "$complete"; then exit 0; fi
fi
stage=$(mktemp -d "$store/.prepare.XXXXXX")
trap 'rm -rf "$stage"' EXIT
while read -r digest bytes; do
    leaf="sha256-$digest"
    blob="$store/blobs/$leaf"
    valid() {
        [[ -f "$1" && $(stat -f %z "$1") == "$bytes" ]] &&
            [[ $(/usr/bin/openssl dgst -sha256 -r "$1" | cut -d' ' -f1) == "$digest" ]]
    }
    if valid "$blob"; then continue; fi
    localBlob="$HOME/.ollama/models/blobs/$leaf"
    if valid "$localBlob"; then
        ln "$localBlob" "$stage/$leaf" 2>/dev/null || cp "$localBlob" "$stage/$leaf"
    else
        /usr/bin/curl -fLsS --retry 3 --connect-timeout 15 --speed-limit 1024 --speed-time 120 \
            "https://registry.ollama.ai/v2/library/gemma4/blobs/sha256:$digest" -o "$stage/$leaf"
        valid "$stage/$leaf" || exit 1
    fi
    mv -f "$stage/$leaf" "$blob"
done < "$files/blobs.txt"
cp "$files/manifest.json" "$stage/manifest"
mv -f "$stage/manifest" "$manifest"
