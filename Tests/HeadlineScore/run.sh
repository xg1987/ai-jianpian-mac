#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
testfile=$(mktemp -d)
trap 'rm -rf "$testfile"' EXIT
{
  echo 'struct CaptionBlock { let text: String }'
  sed '/@MainActor static func generate/,$d' Editroom/Magic/HeadlinePlanner.swift
  cat <<'SWIFT'
}
let words = "大家都觉得这个餐饮属火，不对属水。因为火运嘛。"
let title = HeadlinePlan.contrast(words).first!
for total in [80,83,89,90,91,100] {
    let pick = HeadlinePlan.Pick(title:title,quote:words,reason:"反差",scores:[total-75,20,15,15,15,10])
    let allowed = HeadlinePlan.valid(pick,source:words)
    precondition(allowed == (total >= 90))
    print(total, allowed)
}
let mismatch = HeadlinePlan.Pick(title:"卖农资为何属水不属木？\n流通买卖与制造本不同",quote:"老师，我是做医疗器械的，那我不应该属金吗？",reason:"反差",scores:HeadlinePlan.limits)
precondition(!HeadlinePlan.valid(mismatch,source:mismatch.quote+"卖农资属水不属木"))
print("Mismatched quote rejected")
SWIFT
} > "$testfile/main.swift"
swift "$testfile/main.swift"
