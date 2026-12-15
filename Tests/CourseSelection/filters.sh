#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
{
    echo 'import SwiftUI
enum Theme { static let text = Color.white, onText = Color.black, raised = Color.gray }
enum CourseTopics {'
    sed -n '/nonisolated static func rangeKey(/,/^    }/p' Editroom/Engine/CourseTopics.swift
    sed -n '/nonisolated static func matchingRange(/,/^    }/p' Editroom/Engine/CourseTopics.swift
    echo '}'
    sed '/^extension CourseTopics {/,$d' Editroom/Engine/CourseRecommendations.swift
} > "$d/Support.swift"
swiftc -parse-as-library "$d/Support.swift" Editroom/UI/CourseReaderFilters.swift Tests/CourseSelection/Filters.swift -o "$d/check"
"$d/check"
