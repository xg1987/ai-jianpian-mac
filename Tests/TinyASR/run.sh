#!/bin/bash
# Offline contract tests. No installed engine, real media or personal defaults.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
d=$(mktemp -d "${TMPDIR:-/tmp}/tinyasr-test.XXXXXXXX")
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/home" "$d/tmp"
export CFFIXED_USER_HOME="$d/home" HOME="$d/home" TMPDIR="$d/tmp"
{
    echo 'import Foundation'
    sed -n '/^struct Transcript: Codable, Hashable {/,/^}/p; /^enum TranscriptionStep: /,/^}/p' Editroom/Engine/Transcripts.swift
    echo 'enum ChineseCaptions {'
    sed -n '/^    static func isHan(/,/^    }/p' Editroom/Model/Captions.swift
    echo '}
    enum CaptionCache {'
    sed -n '/^    static func canReuse(/,/^    }/p' Editroom/UI/SpeechToolsPanel.swift
    echo '}'
} > "$d/Types.swift"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$d/modules" \
    "$d/Types.swift" Editroom/Engine/ChineseASR.swift Tests/TinyASR/main.swift -o "$d/check"
cd "$d"
./check
