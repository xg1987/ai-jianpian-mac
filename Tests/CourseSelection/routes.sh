#!/bin/bash
# Compile the production picker and router with isolated preferences. No real credentials or network.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
cat <<'SWIFT'
import Foundation
let suite = "test.course.route." + UUID().uuidString
let isolated = UserDefaults(suiteName:suite)!
enum OnlineEditor:CaseIterable {
    case openai
    var modelID:String { "only-for-api" }
    var hasKey:Bool { true }
    var savedBase:String { "https://example.invalid" }
    func endpoint(for base:String) throws -> URL { URL(string:base)! }
    static var reads = 0
    func key() throws -> String { Self.reads += 1; return "test" }
}
struct HeadlineCommand {
    let kind: MagicAgent.Kind
    let executable:URL?
    let model,effort:String
}
enum HeadlineRoute {
    case local, api(OnlineEditor,String,String), command(HeadlineCommand)
}
struct MCPToolError:Error { init(_ message:String) {} }
final class AgentConnect {
    static let shared = AgentConnect()
    var codexCLI:URL?
}
final class MagicAgent {
    enum Kind:String { case chatgpt }
    struct ModelOption {
        let id:String
        let efforts = ["low","medium","high","xhigh","max"]
        let defaultEffort = "medium"
    }
    static let shared = MagicAgent()
    var tab:MagicAgent { self }
    var kind:Kind? { .chatgpt }
    func onlineEditor(for kind:Kind) -> OnlineEditor? { .openai }
    var codexOptions = [ModelOption(id:"first"),ModelOption(id:"saved")]
    func refreshCodexCatalog() {}
    func models(for kind:Kind) -> [ModelOption] { codexOptions }
SWIFT
sed -n '/^    private func selectedOption(/,/^    }/p; /^    func courseCodexCommand()/,/^    }/p; /^    func model(for kind:/,/^    }/p; /^    func effort(for kind:/,/^    }/p; /^    static func effortName(/,/^    }/p' Editroom/Magic/MagicAgent.swift
echo '}'
sed -n '/^enum CourseTopicRoute:/,/^}/p' Editroom/Engine/CourseTopics.swift
echo 'final class CourseTopics {
    var cloudAccessBlocked = false
    func route() -> Provider? { onlineProvider() }'
sed -n '/^    enum Provider {/,/^    }/p; /^    func editingRoute()/,/^    }/p; /^    private func onlineProvider()/,/^    }/p' Editroom/Engine/CourseTopics.swift
cat <<'SWIFT'
}
defer { isolated.removePersistentDomain(forName:suite) }
let service = CourseTopics()
precondition(service.route() == nil && OnlineEditor.reads == 0)
guard case .local = try service.editingRoute() else { fatalError("local planning") }
isolated.set(true,forKey:"courseTopics.useCloud")
guard case .online(_, "only-for-api", _, _) = service.route() else { fatalError("legacy API") }
guard case .api(.openai,"only-for-api","https://example.invalid") = try service.editingRoute() else { fatalError("API planning") }
isolated.set(CourseTopicRoute.local.rawValue,forKey:CourseTopicRoute.key)
precondition(service.route() == nil)
isolated.set("saved",forKey:"magicModel.chatgpt")
isolated.set("high",forKey:"magicEffort.chatgpt")
isolated.set(CourseTopicRoute.chatGPT.rawValue,forKey:CourseTopicRoute.key)
guard case .headlineCLI(let command) = service.route() else { fatalError("Codex must not fall through to an API key") }
precondition(command.executable == nil && command.model == "saved" && command.effort == "high")
guard case .command(let missing) = try service.editingRoute(), missing.executable == nil else { fatalError("silent fallback") }
AgentConnect.shared.codexCLI = URL(fileURLWithPath:"/fixture/codex")
let agent = MagicAgent.shared
for level in ["medium","low","high","xhigh","max","medium"] {
    isolated.set(level,forKey:"magicEffort.chatgpt")
    guard case .headlineCLI(let topics) = service.route(), case .command(let planner) = try service.editingRoute() else { fatalError("lost ChatGPT") }
    precondition(planner.model == agent.model(for:.chatgpt) && topics.model == planner.model)
    precondition(topics.effort == level && planner.effort == level && agent.effort(for:.chatgpt) == level)
    precondition(command.effort == "high", "later choice changed the earlier command")
    print("PASS UI, course topics and planner",MagicAgent.effortName(level),level)
}
isolated.set("only-for-api",forKey:"magicModel.chatgpt")
isolated.set("unknown",forKey:"magicEffort.chatgpt")
guard case .headlineCLI(let connected) = service.route() else { fatalError("Codex") }
precondition(connected.model == "first" && connected.effort == "medium" && connected.executable != nil)
guard case .command(let planner) = try service.editingRoute(), planner.model == connected.model, planner.executable == connected.executable else { fatalError("unmatched planner") }
isolated.set("unknown",forKey:CourseTopicRoute.key)
precondition(service.route() == nil && OnlineEditor.reads == 2)
print("PASS local default, explicit opt-out, legacy API, missing Codex, model pinning, no credential cross-over")
SWIFT
} | sed 's/UserDefaults.standard/isolated/g' > "$tmp/main.swift"
swift "$tmp/main.swift"
