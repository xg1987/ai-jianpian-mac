#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="${DERIVED_FILE_DIR:-build}/picture-runtime"
mkdir -p "$dir"
archive="$dir/ollama-darwin.tgz"
if [[ ! -f "$archive" ]]; then
    curl --fail --location --retry 2 https://github.com/ollama/ollama/releases/download/v0.20.2/ollama-darwin.tgz -o "$archive.tmp"
    mv "$archive.tmp" "$archive"
fi
echo "fe2d0b2ea360a5765f9ab751cd8d615501393aff5345e21890cc0330f43aea44  $archive" | shasum -a 256 -c -
mkdir -p "$1"
tar -xzf "$archive" -C "$1"
cp Vendor/Ollama-LICENSE.txt "$1/LICENSE"
ditto Vendor/PictureModel "$1/PictureModel"
ditto Vendor/CourseTopicModel "$1/CourseTopicModel"
