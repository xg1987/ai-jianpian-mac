#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
testfile=$(mktemp -d)
trap 'rm -rf "$testfile"' EXIT
{
  echo 'struct CaptionBlock { let text: String }'
sed -n '/^enum CourseClaim {/,/^}/p' Editroom/Engine/CourseRecommendations.swift
  sed '/@MainActor static func generate/,$d' Editroom/Magic/HeadlinePlanner.swift
  cat <<'SWIFT'
}
let words = "大家都觉得这个餐饮属火，不对属水。因为火运嘛。"
let title = HeadlinePlan.contrast(words).first!
for total in [75,78,79,80,85,100] {
    let pick = HeadlinePlan.Pick(title:title,quote:words,reason:"反差",scores:[total-75,20,15,15,15,10])
    let allowed = HeadlinePlan.valid(pick,source:words)
    precondition(allowed == (total >= 80))
    print(total, allowed)
}
let talk = "孩子越催越不动，到底在等什么？孩子担心一动笔就被挑错。"
let focus = HeadlinePlan.Focus(subject:"孩子",opening:"孩子越催越不动",lead:talk)
func rated(_ scores:[Int]) -> HeadlinePlan.Pick {
    .init(title:"孩子越催越不动\n到底在等什么？",quote:talk,reason:"疑问",scores:scores,angle:"悬念好奇型")
}
let low = rated([15,16,11,10,15,8])
let high = rated([20,16,11,10,15,8])
let untrue = rated([25,20,15,15,14,10])
let invalid = rated([25,20,15,15,15,11])
let pending = HeadlinePlan(source:talk,picks:[],focus:focus,alternatives:[untrue,invalid,low,low]).checked()
precondition(pending.picks.isEmpty && pending.alternatives == [low])
precondition(HeadlinePlan.improvement(low).contains("开头"))
precondition(HeadlinePlan(source:talk,picks:[high],focus:focus,alternatives:[low]).checked().alternatives == nil)
precondition(HeadlinePlan(source:talk,picks:[low],focus:focus).checked().picks.isEmpty)
let wrongOpening = HeadlinePlan.Focus(subject:"挑错",opening:"孩子越催越不动",lead:talk)
precondition(HeadlinePlan(source:talk,picks:[high],focus:wrongOpening,alternatives:[low]).checked().alternatives == nil)
precondition(HeadlinePlan(source:"无关选段",picks:[],focus:focus,alternatives:[low]).checked().alternatives == nil)
let legacy = try JSONDecoder().decode(HeadlinePlan.self,from:Data(#"{"source":"旧稿","picks":[]}"#.utf8))
precondition(legacy.alternatives == nil && legacy.focus == nil)
print("PASS 75/80, duplicate, malformed ratings, stale quote, changed opening, old documents")
// Replay the scores and line breaks from the local model on the synthetic clip.
let story = talk + "先问孩子哪道题想自己试，再把讲解留到他主动开口的时候。"
let clipped = HeadlinePlan.Pick(title:"一动笔就被挑错孩子为何\n先问想试哪题再等他开口", quote:story, reason:"问题", scores:[22,18,14,12,15,8], angle:"悬念好奇型")
let complete = HeadlinePlan.Pick(title:"先问孩子想试哪道题\n讲解留到他主动开口", quote:story, reason:"方法", scores:[22,18,12,10,15,9], angle:"价值获得型")
let unreadable = HeadlinePlan.Pick(title:complete.title,quote:story,reason:"语序",scores:[25,20,15,15,15,0],angle:"价值获得型")
let restored = HeadlinePlan(source:story,picks:[clipped,complete],focus:focus,alternatives:[unreadable,low]).checked()
precondition(clipped.total == 89 && !HeadlinePlan.valid(clipped,source:story))
precondition(complete.total == 86 && restored.picks == [complete] && restored.alternatives == [low])
precondition(unreadable.total == 90 && !HeadlinePlan.grounded(unreadable,source:story))
for line in ["孩子动笔前为何", "家长该怎么", "孩子拖延为什么", "明天上课有何"] {
    precondition(HeadlinePlan.unfinishedQuestion(line),line)
}
for line in ["你知道为什么", "这究竟是为何？", "孩子为何不动笔？", "孩子碰到难题怎么办", "到底在等什么？"] {
    precondition(!HeadlinePlan.unfinishedQuestion(line),line)
}
print("PASS clipped 89 rejected, complete 86 first, unreadable 90 rejected, 75 retained for editing")
let mismatch = HeadlinePlan.Pick(title:"卖农资为何属水不属木？\n流通买卖与制造本不同",quote:"老师，我是做医疗器械的，那我不应该属金吗？",reason:"反差",scores:HeadlinePlan.limits)
precondition(!HeadlinePlan.valid(mismatch,source:mismatch.quote+"卖农资属水不属木"))
print("Mismatched quote rejected")
let timeClaim = HeadlinePlan.Pick(title:"餐饮老板为何今年难做\n餐饮行业好不好干",quote:"所以说为什么餐饮行业现在不好干呢",reason:"时间",scores:HeadlinePlan.limits)
precondition(!HeadlinePlan.valid(timeClaim,source:timeClaim.quote))
let unsupported = HeadlinePlan.Pick(title:"行业不好干有原因\n误以为属火才苦",quote:words,reason:"测试",scores:HeadlinePlan.limits)
precondition(!HeadlinePlan.valid(unsupported,source:words))
let choices = ["你也以为餐饮属火？","餐饮到底属什么？","餐饮究竟属水吗？","餐饮属火还是属水？","如何判断餐饮五行？"]
var entries = zip(HeadlinePlan.angles,choices).enumerated().map { i, pair in
    HeadlinePlan.Pick(title:pair.1+"\n老师为何说属水？",quote:words,reason:"依据",scores:[15+i,20,15,15,15,10],angle:pair.0)
}
entries.append(.init(title:"餐饮五行有何误区？\n老师为何说属水？",quote:words,reason:"反差",scores:HeadlinePlan.limits,angle:HeadlinePlan.angles[0]))
for title in ["餐饮老板彻夜失眠\n老师为何说属水？", "你也以为餐饮属水？\n为什么老师说属火？", "餐饮老板的烦恼\n从小没人喜欢他", "餐饮属火还是水？\n餐饮老板已离婚"] {
    let fake = HeadlinePlan.Pick(title:title,quote:words,reason:"反差",scores:HeadlinePlan.limits,angle:HeadlinePlan.angles[0])
    precondition(HeadlinePlan.winners([fake],source:words).isEmpty,title)
}
let best = HeadlinePlan.winners(entries,source:words)
precondition(best.count == 5 && best.first?.total == 100 && Set(best.compactMap(\.angle)).count == 5)
let old = HeadlinePlan.Pick(title:title,quote:words,reason:"旧版",scores:HeadlinePlan.limits)
let decoded = try JSONDecoder().decode(HeadlinePlan.Pick.self,from:JSONEncoder().encode(old))
precondition(decoded.angle == nil && HeadlinePlan.winners([decoded],source:words).isEmpty)
let quote = "餐饮属水。大家都觉得这个餐饮属火不对，属水。餐饮老板肯定属水，他是靠翻台率"
let mismatchQuote = "所以说为什么餐饮行业现在不好干呢？如果说餐饮行业属火，现在餐饮行业会好干的，因为火运嘛。"
let bad = HeadlinePlan.Pick(title:"火运好干为何不行\n餐饮本相其实是水",quote:mismatchQuote,reason:"对比",scores:HeadlinePlan.limits,angle:HeadlinePlan.angles[1])
precondition(!HeadlinePlan.valid(bad,source:quote+mismatchQuote))
let exact = HeadlinePlan.Pick(title:HeadlinePlan.contrast(quote).first!,quote:quote,reason:"反差",scores:HeadlinePlan.limits,angle:HeadlinePlan.angles[0])
let tied = HeadlinePlan.Pick(title:"餐饮五行怎么看？\n餐饮老板如何判断",quote:quote,reason:"疑问",scores:HeadlinePlan.limits,angle:HeadlinePlan.angles[1])
precondition(HeadlinePlan.winners([tied,exact],source:quote).first == exact)
let viralSource = "看个极光干嘛我也是身弱的那明年是燥火年我要去趟东北通过地脉导引之气平衡东北冬天水的资源非常丰富"
let viralPick = HeadlinePlan.Pick(title:"身弱怕明年火太旺？\n去极寒之地补水绝了",quote:viralSource,reason:"痛点对比",scores:[22,18,13,13,15,9],angle:HeadlinePlan.angles[0])
// “补水绝了” asserts a result the cited lines never established.
precondition(!HeadlinePlan.valid(viralPick,source:viralSource))
for (claim,source) in [("餐饮老板亏百万\n老师为何说属水？",words),
                       ("孩子一定要报班\n报班能帮助孩子吗","孩子不需要报班，报班能帮助孩子吗"),
                       ("孩子需要报班吗\n报班能帮助孩子吗","孩子不需要报班，报班能帮助孩子吗"),
                       ("家里存款有三万\n存款应该怎么花","家里存款有三千，存款应该怎么花"),
                       ("孩子今年考了第一\n存款应该怎么花","孩子今年上学，存款应该怎么花") ] {
    let fake = HeadlinePlan.Pick(title:claim,quote:source,reason:"原话",scores:HeadlinePlan.limits)
    precondition(!HeadlinePlan.valid(fake,source:source),claim)
}
precondition(!CourseClaim.faithfulClaim("需要报班", quote:"孩子不需要报班"))
precondition(!CourseClaim.faithfulClaim("孩子不喜欢读书", quote:"孩子喜欢读书"))
precondition(CourseClaim.faithfulClaim("特别喜欢读书", quote:"我的孩子特别喜欢读书"))
let grounded = HeadlinePlan.Pick(title:"孩子不需要报班\n父母应该怎么办？",quote:"孩子不需要报班，父母应该怎么办？",reason:"提问",scores:HeadlinePlan.limits)
precondition(HeadlinePlan.valid(grounded,source:grounded.quote))
let hookSource = "为什么很多人总觉得特别累没有精神，其实关键不在你缺什么，先别乱补，精力全耗在这几件小事里。"
let hookPick = HeadlinePlan.Pick(title:"总觉得累没精神？\n先别补！可能耗在这",quote:hookSource,reason:"悬念痛点",scores:[22,18,13,12,15,9],angle:HeadlinePlan.angles[2])
precondition(HeadlinePlan.valid(hookPick,source:hookSource))
print("5 categories, top score, direct contrast, viral headlines, legacy decode passed")
SWIFT
} > "$testfile/main.swift"
swift "$testfile/main.swift"
