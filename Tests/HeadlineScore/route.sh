#!/bin/bash
# Exercise the actual router, plan, validator and CLI process path without using accounts.
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cat > "$d/mock" <<'MOCK'
#!/bin/bash
set -eu
case "$*" in
  *"--model fail"*) exit 17 ;;
  *"--model wait"*) exec /bin/sleep 5 ;;
  *"--model test-"*) ;;
  *) exit 2 ;;
esac
case "$(cat)" in
  *"独立审稿人"*) echo '{"ratings":[{"id":0,"line":0,"titleHook":true,"reason":"反差","hook":25,"empathy":20,"curiosity":15,"contrast":15,"truth":15,"clarity":10}]}' ;;
  *"课堂短视频标题策划"*) echo '{"反常识型":[{"first":"你也以为餐饮属火？","second":"老师为何说属水？"}]}' ;;
  *) exit 3 ;;
esac
MOCK
chmod 700 "$d/mock"
{
cat <<'SWIFT'
import Foundation
struct CaptionBlock { let text:String }
// This harness exercises non-course dispatch. Timeline checks run in ClassroomDirector.
enum CourseContinuity {
    struct TitleContext {
        struct Proof { let title:String }
        var proof:Proof? { fatalError() }
        var timelineLead:String? { fatalError() }
        var tailTranscript:String { fatalError() }
        var end:Double { fatalError() }
        func issue(_ title:String,audience:Bool) -> String? { fatalError() }
        func unanswered(_ title:String) -> [String] { fatalError() }
    }
}
struct ClassroomDefaults { static var current:Self? { nil }; let angle:String }
struct MCPToolError: LocalizedError {
    var errorDescription:String?
    init(_ message:String) { errorDescription = message }
}
enum OnlineEditor:String {
    case openai, gemini, qwen, deepseek, doubao, grok
    var name:String { rawValue }
    var modelID:String { "test-" + rawValue }
    var savedBase:String { "https://example.invalid" }
    var hasKey:Bool { true }
    func endpoint(for base:String) throws -> URL { URL(string:base)! }
    func key() throws -> String { "stub" }
}
@MainActor final class AgentConnect {
    static let shared = AgentConnect()
    let codexCLI = URL(fileURLWithPath:CommandLine.arguments[1])
    var claudeCLI:URL? { codexCLI }
    var geminiCLI:URL? { codexCLI }
}
@MainActor final class MagicAgent {
    static var environment:[String:String] { ["PATH":"/usr/bin:/bin"] }
    var chatGPTConnection = ChatGPTConnection.codex
    var geminiConnection = GeminiConnection.cli
    func model(for kind:Kind) -> String { "test-" + kind.rawValue }
    func effort(for kind:Kind) -> String { kind == .gemini ? "" : "high" }
SWIFT
sed -n '/    enum Kind:/,/^    }/p; /    enum ChatGPTConnection:/,/^    }/p; /    enum GeminiConnection:/,/^    }/p; /    func onlineEditor(for kind:/,/^    }/p' Editroom/Magic/MagicAgent.swift
echo '}'
cat Editroom/Magic/HeadlineRoute.swift
sed -n '/^enum CourseClaim {/,/^}/p' Editroom/Engine/CourseRecommendations.swift
sed '/^struct HeadlineButton/,$d' Editroom/Magic/HeadlinePlanner.swift
cat <<'SWIFT'
@MainActor final class CourseTopicRuntime {
    static var starts = 0
    func endpoint() async throws -> URL { Self.starts += 1; return URL(fileURLWithPath:"/") }
    func stop() {}
}
@MainActor struct CourseTopics {
    let runtime:CourseTopicRuntime
    static var calls:[String] = []
    static var testMode = ""
SWIFT
sed -n '/^    enum Provider {$/,/^    }/p' Editroom/Engine/CourseTopics.swift
cat <<'SWIFT'
    func reply(instruction:String,prompt:String,schema:[String:Any],with provider:Provider,temperature:Double,outputTokens:Int,headline:Bool) async throws -> Data {
        precondition(headline)
        switch provider {
        case let .headlineCLI(c):
            Self.calls.append(c.model)
            return Data(try await c.reply(instruction:instruction,prompt:prompt,schema:schema).utf8)
        case .online(_,let id,_,_): Self.calls.append(id)
        case .qwen: Self.calls.append("local")
        case .apple: fatalError()
        }
        if ["flat","missing-hook","rehook"].contains(Self.testMode) {
            if instruction.contains("独立审稿人") {
                let fields = schema["properties"] as! [String:Any]
                let ratings = fields["ratings"] as! [String:Any]
                let item = ratings["items"] as! [String:Any]
                precondition((item["required"] as! [String]).contains("titleHook") && instruction.contains(HeadlinePlan.hookReview))
                var row:[String:Any] = ["id":0,"line":0,"reason":"只有主题没有具体看点","hook":25,"empathy":20,
                                         "curiosity":15,"contrast":15,"truth":15,"clarity":10]
                if Self.testMode != "missing-hook" {
                    row["titleHook"] = Self.testMode == "rehook" && prompt.contains("孩子越催越不动 / 到底在等什么？")
                }
                return try JSONSerialization.data(withJSONObject:["ratings":[row]])
            }
            precondition(instruction.contains(HeadlinePlan.hookBrief))
            if Self.testMode != "missing-hook" && Self.calls.count == 3 {
                precondition(prompt.contains("只有主题没有具体看点"))
                if Self.testMode == "rehook" {
                    return Data(#"{"悬念好奇型":[{"first":"孩子越催越不动","second":"到底在等什么？"}]}"#.utf8)
                }
            }
            return Data("{}".utf8)
        }
        if Self.testMode == "clipped" {
            if instruction.contains("独立审稿人") {
                precondition(!prompt.contains("挑错孩子为何") && prompt.contains("先问孩子想试哪道题"))
                return Data(#"{"ratings":[{"id":0,"line":0,"titleHook":true,"reason":"方法","hook":22,"empathy":18,"curiosity":12,"contrast":10,"truth":15,"clarity":9}]}"#.utf8)
            }
            if Self.calls.count == 1 {
                return Data(#"{"悬念好奇型":[{"first":"一动笔就被挑错孩子为何","second":"先问想试哪题再等他开口"}]}"#.utf8)
            }
            if Self.calls.count == 2 { precondition(prompt.contains("问句被截断")) }
            return Data(#"{"价值获得型":[{"first":"先问孩子想试哪道题","second":"讲解留到他主动开口"}]}"#.utf8)
        }
        if Self.testMode == "interrupted" {
            if instruction.contains("独立审稿人") {
                return Data(#"{"ratings":[{"id":0,"line":0,"titleHook":true,"reason":"反差","hook":15,"empathy":16,"curiosity":11,"contrast":10,"truth":15,"clarity":8}]}"#.utf8)
            }
            if Self.calls.count > 2 {
                precondition(prompt.contains("开头点出原话中的具体问题"))
                throw URLError(.timedOut)
            }
        }
        if Self.testMode == "timeout" { throw URLError(.timedOut) }
        if Self.testMode == "malformed" { return Data("{".utf8) }
        if Self.testMode == "invalid-rating" && instruction.contains("独立审稿人") {
            return Data(#"{"ratings":[]}"#.utf8)
        }
        if Self.testMode == "untrue", instruction.contains("独立审稿人") {
            return Data(#"{"ratings":[{"id":0,"line":0,"titleHook":true,"reason":"事实不符","hook":25,"empathy":20,"curiosity":15,"contrast":15,"truth":14,"clarity":10}]}"#.utf8)
        }
        if let score = Int(Self.testMode), instruction.contains("独立审稿人") {
            return Data("{\"ratings\":[{\"id\":0,\"line\":0,\"titleHook\":true,\"reason\":\"反差\",\"hook\":\(score-75),\"empathy\":20,\"curiosity\":15,\"contrast\":15,\"truth\":15,\"clarity\":10}]}".utf8)
        }
        if instruction.contains("独立审稿人") {
            return Data(#"{"mood":"开阔","line":0,"effect":"反转","ratings":[{"id":0,"line":0,"titleHook":true,"reason":"反差","hook":25,"empathy":20,"curiosity":15,"contrast":15,"truth":15,"clarity":10}]}"#.utf8)
        }
        return Data("{}".utf8)
    }
}
@main struct Test {
    @MainActor static func main() async throws {
        let agent = MagicAgent()
        let source = "大家都觉得这个餐饮属火，不对属水。因为火运嘛。"
        func check(_ route:HeadlineRoute, _ id:String) async throws {
            CourseTopics.calls = []
            let plan = try await HeadlinePlan.generate(source,seed:nil,route:route) { _ in }
            precondition(CourseTopics.calls == [id,id,id,id], "\(route) \(CourseTopics.calls)")
            precondition(plan.generatedBy == route.identity && plan.picks.first?.total == 100)
            if case .command = route { precondition(plan.sound == nil) } else {
                precondition(plan.sound?.mood == "开阔" && plan.sound?.effect == "反转" && plan.sound?.line == 0)
            }
            print("PASS generation and review", route.identity)
        }
        let pinned = agent.headlineRoute(for:.chatgpt)
        let absent:[HeadlineRoute] = [.command(.init(kind:.chatgpt,executable:nil,model:"none",effort:"")), .api(.openai,"","")]
        for route in absent {
            do {
                _ = try await route.provider(runtime:CourseTopicRuntime())
                fatalError("unavailable provider unexpectedly connected")
            } catch is MCPToolError {}
        }
        precondition(CourseTopicRuntime.starts == 0)
        try await check(pinned,"test-chatgpt")
        try await check(agent.headlineRoute(for:.claude),"test-claude")
        try await check(agent.headlineRoute(for:.gemini),"test-gemini")
        agent.chatGPTConnection = .apiKey
        agent.geminiConnection = .apiKey
        for kind in MagicAgent.Kind.allCases where kind != .claude {
            try await check(agent.headlineRoute(for:kind),kind == .chatgpt ? "test-openai" : "test-" + kind.rawValue)
        }
        guard case .command(let c) = pinned else { fatalError() }
        for mode in ["fail","wait"] {
            let cmd = HeadlineCommand(kind:c.kind,executable:c.executable,model:mode,effort:"high")
            let t = Task { try await HeadlinePlan.generate(source,seed:nil,route:.command(cmd)) { _ in } }
            if mode == "wait" { try await Task.sleep(for:.milliseconds(200)); t.cancel() }
            do { _ = try await t.value; fatalError() }
            catch is CancellationError { precondition(mode == "wait") }
            catch { precondition(mode == "fail" && error.localizedDescription.contains("17")) }
        }
        let proposal = HeadlinePlan.contrast(source)[0]
        let api = agent.headlineRoute(for:.chatgpt)
        for (mode,reason) in [("timeout","超时"),("malformed","格式"),("invalid-rating","格式"),("flat","缺少钩子"),("missing-hook","格式"),("75","75"),("79","79"),("untrue","真实性"),("80","")] {
            CourseTopics.testMode = mode
            CourseTopics.calls = []
            let decision = try await HeadlinePlan.resolve(source,proposal:proposal,previous:nil,route:api) { _ in }
            precondition(CourseTopics.calls.allSatisfy { $0 == "test-openai" })
            if mode == "80" {
                precondition(!decision.provisional && decision.title == proposal && decision.notice?.contains("1/5") == true)
                precondition(decision.plan?.picks.first?.total == 80 && CourseTopics.calls.count == 4)
            } else if let score = Int(mode) {
                precondition(decision.provisional && decision.title.isEmpty && decision.notice?.contains(reason) == true)
                let plan = try JSONDecoder().decode(HeadlinePlan.self,from:JSONEncoder().encode(decision.plan!)).checked()
                precondition(plan.picks.isEmpty && plan.alternatives?.count == 1 && plan.alternatives?.first?.total == score)
                precondition(HeadlinePlan.grounded(plan.alternatives![0],source:source) && !HeadlinePlan.valid(plan.alternatives![0],source:source))
                let keep = try await HeadlinePlan.resolve(source,proposal:proposal,previous:"手工标题",route:api,refresh:true) { _ in }
                precondition(keep.title == "手工标题" && !keep.provisional)
            } else {
                precondition(decision.provisional && decision.plan == nil && decision.notice?.contains(reason) == true, "\(mode) \(String(describing:decision.notice))")
                precondition(decision.title.isEmpty)
                if mode == "flat" || mode == "missing-hook" {
                    if mode == "flat" { precondition(CourseTopics.calls.count == 4) }
                    CourseTopics.calls = []
                    let kept = try await HeadlinePlan.resolve(source,proposal:proposal,previous:"手工标题",route:api,refresh:true) { _ in }
                    precondition(kept.title == "手工标题" && !kept.provisional && kept.plan == nil)
                }
            }
            print("PASS",mode,decision.notice ?? "original proposal accepted")
        }
        CourseTopics.testMode = "interrupted"
        CourseTopics.calls = []
        let partial = try await HeadlinePlan.resolve(source,proposal:proposal,previous:nil,route:api,refresh:true) { _ in }
        precondition(partial.title.isEmpty && partial.plan?.alternatives?.first?.total == 75 && CourseTopics.calls.count == 3)
        print("PASS targeted rewrite and candidate recovery after timeout")
        CourseTopics.testMode = "clipped"
        CourseTopics.calls = []
        let clip = "孩子越催越不动，到底在等什么？孩子担心一动笔就被挑错。先问孩子哪道题想自己试，再把讲解留到他主动开口的时候。"
        let focus = HeadlinePlan.Focus(subject:"孩子",opening:"孩子越催越不动",lead:clip)
        let fixed = try await HeadlinePlan.resolve(clip,proposal:nil,previous:nil,route:api,refresh:true,focus:focus) { _ in }
        precondition(fixed.title == "先问孩子想试哪道题\n讲解留到他主动开口" && fixed.plan?.picks.first?.total == 86)
        precondition(fixed.plan?.picks.count == 1 && !fixed.provisional && CourseTopics.calls.count == 4)
        print("PASS incomplete question rejected before review and successfully rewritten")
        CourseTopics.testMode = "rehook"
        CourseTopics.calls = []
        let rewritten = try await HeadlinePlan.resolve(clip,proposal:fixed.title,previous:nil,route:api,refresh:true) { _ in }
        precondition(rewritten.title == "孩子越催越不动\n到底在等什么？" && !rewritten.provisional)
        precondition(rewritten.plan?.picks.count == 1 && (rewritten.plan?.alternatives ?? []).isEmpty && CourseTopics.calls.count == 5)
        print("PASS flat title veto followed by grounded rewrite and independent approval")
        CourseTopics.testMode = ""
        let stop = Task { try await HeadlinePlan.resolve(source,proposal:nil,previous:nil,route:.command(.init(kind:c.kind,executable:c.executable,model:"wait",effort:""))) { _ in } }
        try await Task.sleep(for:.milliseconds(200))
        stop.cancel()
        do { _ = try await stop.value; fatalError("Cancelled request created a draft") }
        catch is CancellationError {}
        CourseTopics.testMode = "timeout"
        let keep = try await HeadlinePlan.resolve(source,proposal:nil,previous:"手工标题",route:api,refresh:true) { _ in }
        precondition(keep.title == "手工标题" && !keep.provisional)
        let short = try await HeadlinePlan.resolve("先听孩子说完",proposal:nil,previous:nil,route:api) { _ in }
        precondition(short.provisional && short.title.isEmpty)
        let missing = try await HeadlinePlan.resolve("",proposal:"不存在的观点",previous:nil,route:api) { _ in }
        precondition(missing.title.isEmpty && missing.notice?.contains("手填") == true)
        let sentence = "为什么同样努力结果却不同？"
        let formatted = HeadlinePlan.excerptTitle(sentence,proposal:nil)!
        precondition(formatted.contains("努力") && formatted.replacingOccurrences(of:"\n",with:"") == sentence)
        let lines = "大家好\n为什么要学会倾听？\n不同话题"
        precondition(HeadlinePlan.excerptTitle(lines,proposal:"大家好\n不同话题") == "为什么要学会倾听？")
        CourseTopics.testMode = ""
        precondition(CourseTopicRuntime.starts == 0)
        try await check(agent.headlineRoute(for:nil),"local")
        precondition(CourseTopicRuntime.starts == 1)
        print("PASS pinned model, failure, cancellation, explicit local only")
    }
}
SWIFT
} > "$d/Test.swift"
swiftc -parse-as-library "$d/Test.swift" -o "$d/test"
"$d/test" "$d/mock"
