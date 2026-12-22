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
final class AgentConnect {
    static let shared = AgentConnect()
    var codexCLI:URL?
}
final class MagicAgent {
    enum Kind { case chatgpt }
    struct ModelOption {
        let id:String
        let efforts = ["medium","high"]
        let defaultEffort = "medium"
    }
    static let shared = MagicAgent()
    var tab:MagicAgent { self }
    var kind:Kind? { .chatgpt }
    func onlineEditor(for kind:Kind) -> OnlineEditor? { .openai }
    var codexOptions = [ModelOption(id:"first"),ModelOption(id:"saved")]
    func refreshCodexCatalog() {}
SWIFT
sed -n '/^    func courseCodexCommand()/,/^    }/p' Editroom/Magic/MagicAgent.swift
echo '}'
sed -n '/^enum CourseTopicRoute:/,/^}/p' Editroom/Engine/CourseTopics.swift
echo 'final class CourseTopics {
    var cloudAccessBlocked = false
    func route() -> Provider? { onlineProvider() }'
sed -n '/^    enum Provider {/p; /^    private func onlineProvider()/,/^    }/p' Editroom/Engine/CourseTopics.swift
cat <<'SWIFT'
}
defer { isolated.removePersistentDomain(forName:suite) }
let service = CourseTopics()
precondition(service.route() == nil && OnlineEditor.reads == 0)
isolated.set(true,forKey:"courseTopics.useCloud")
guard case .online(_, "only-for-api", _, _) = service.route() else { fatalError("legacy API") }
isolated.set(CourseTopicRoute.local.rawValue,forKey:CourseTopicRoute.key)
precondition(service.route() == nil)
isolated.set("saved",forKey:"magicModel.chatgpt")
isolated.set("high",forKey:"magicEffort.chatgpt")
isolated.set(CourseTopicRoute.chatGPT.rawValue,forKey:CourseTopicRoute.key)
guard case .headlineCLI(let command) = service.route() else { fatalError("Codex must not fall through to an API key") }
precondition(command.executable == nil && command.model == "saved" && command.effort == "high")
AgentConnect.shared.codexCLI = URL(fileURLWithPath:"/fixture/codex")
isolated.set("only-for-api",forKey:"magicModel.chatgpt")
isolated.set("unknown",forKey:"magicEffort.chatgpt")
guard case .headlineCLI(let connected) = service.route() else { fatalError("Codex") }
precondition(connected.model == "first" && connected.effort == "medium" && connected.executable != nil)
isolated.set("unknown",forKey:CourseTopicRoute.key)
precondition(service.route() == nil && OnlineEditor.reads == 1)
print("PASS local default, explicit opt-out, legacy API, missing Codex, model pinning, no credential cross-over")
SWIFT
} | sed 's/UserDefaults.standard/isolated/g' > "$tmp/main.swift"
swift "$tmp/main.swift"
