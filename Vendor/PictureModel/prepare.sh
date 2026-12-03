#!/bin/bash
# Install the bundled manifest into a private local model store.
set -euo pipefail
files="${2:-$(cd "$(dirname "$0")" && pwd)}"
store="$1"
reference="${3:-library/gemma4/e4b}"
seed="${4:-${OLLAMA_MODELS:-$HOME/.ollama/models}}"
manifest="$store/manifests/registry.ollama.ai/$reference"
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
    localBlob="$seed/blobs/$leaf"
    if valid "$localBlob"; then
        ln "$localBlob" "$stage/$leaf" 2>/dev/null || cp "$localBlob" "$stage/$leaf"
    else
        url="https://registry.ollama.ai/v2/${reference%/*}/blobs/sha256:$digest"
        if [[ "$reference" == library/qwen3.5/9b ]]; then
            mkdir -p "$store/.downloads"
            part="$store/.downloads/$leaf.part"
            if [[ -f "$part" && $(stat -f %z "$part") -ge "$bytes" ]] && ! valid "$part"; then rm -f "$part"; fi
            if ! valid "$part"; then
                /usr/bin/curl -fLsS --retry 3 --connect-timeout 15 --speed-limit 1024 --speed-time 120 \
                    -C - -o "$part" "$url"
            fi
            valid "$part" || exit 1
            mv "$part" "$stage/$leaf"
        else
            /usr/bin/curl -fLsS --retry 3 --connect-timeout 15 --speed-limit 1024 --speed-time 120 \
                "$url" -o "$stage/$leaf"
        fi
        valid "$stage/$leaf" || exit 1
    fi
    mv -f "$stage/$leaf" "$blob"
done < "$files/blobs.txt"
cp "$files/manifest.json" "$stage/manifest"
mv -f "$stage/manifest" "$manifest"
