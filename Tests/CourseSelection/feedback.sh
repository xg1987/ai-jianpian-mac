#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
{
echo 'import Foundation'
sed -n '/^struct SelectionFeedback: Codable {/,/^}/p' Editroom/UI/CourseTranscriptReader.swift
sed -n '/^struct ViewerReport: Codable {/,/^}/p' Editroom/Engine/CourseTopics.swift
cat <<'SWIFT'
let positive = SelectionFeedback(angle:"方法",vote:1,views:800,likes:80,completion:80)
let negative = SelectionFeedback(angle:"观点",vote:-1)
let history = ["a":positive,"b":negative]
let decoded = try JSONDecoder().decode([String:SelectionFeedback].self,from:JSONEncoder().encode(history))
precondition(SelectionFeedback.adjustment("方法",history:decoded) > SelectionFeedback.adjustment("方法",history:["a":SelectionFeedback(angle:"方法",vote:1)]))
precondition(SelectionFeedback.adjustment("观点",history:decoded) < 0)
precondition(SelectionFeedback.adjustment("新话题",history:decoded) == 0)
let report = ViewerReport(score:87,audience:"父母",opening:"提问",risk:"没有明显风险",takeaway:"尊重孩子",quote:"了解孩子的真实想法")
precondition(report.supported(by:"先了解孩子的真实想法。"))
precondition(!report.supported(by:"完全不同的原文"))
print("Feedback persistence, ranking and quote validation passed")
SWIFT
} > "$dir/main.swift"
swift "$dir/main.swift"
