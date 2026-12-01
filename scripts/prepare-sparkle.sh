#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir=build/sparkle
mkdir -p "$dir"
archive="$dir/package.zip"
if [[ ! -f "$archive" ]]; then
  curl --fail --location --retry 2 https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-for-Swift-Package-Manager.zip -o "$archive.tmp"
  mv "$archive.tmp" "$archive"
fi
echo "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a  $archive" | shasum -a 256 -c -
unzip -qo "$archive" -d "$dir"
