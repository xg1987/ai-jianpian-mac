#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
swiftc -parse-as-library Editroom/Magic/AudienceReview.swift Tests/AudienceReview/Tests.swift -o "$d/check"
"$d/check"
