#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
dir="$(mktemp -d)"
trap 'rm -f "$dir/check"; rmdir "$dir"' EXIT
xcrun swiftc -swift-version 5 -O Editroom/Engine/ClassroomEndKeywords.swift Tests/ClassroomEndKeywords/main.swift -o "$dir/check"
"$dir/check"
