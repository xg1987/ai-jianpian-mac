#!/bin/bash
# Test the production request builder and response parser with an in-memory transport.
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
{
cat <<'SWIFT'
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif
enum OnlineEditor { case openai, gemini, qwen, deepseek, doubao, grok }
struct MCPToolError:LocalizedError {
    let message:String
    init(_ text:String){message=text}
    var errorDescription:String? {message}
}
struct Runtime {
    func endpoint() async throws -> URL { fatalError("Unexpected Qwen fallback") }
}
struct HeadlineCommand {
    func reply(instruction:String,prompt:String,schema:[String:Any]) async throws -> String { fatalError() }
}
struct MockSession {
    let code:Int
    let json:String
    func data(for request:URLRequest) async throws -> (Data, URLResponse) {
        let body = try JSONSerialization.jsonObject(with:request.httpBody!) as! [String:Any]
        precondition(body["model"] as? String == "selected-model")
        precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer mock")
        if code == 0 { throw URLError(.timedOut) }
        return (Data(json.utf8),HTTPURLResponse(url:request.url!,statusCode:code,httpVersion:nil,headerFields:nil)!)
    }
}
struct Topics {
    let session:MockSession
    let modelName = "local"
    let runtime = Runtime()
    let usesApple = false
SWIFT
sed -n '/^    enum Provider {$/,/^    }/p; /    enum TopicError:/,/^    }/p; /    func reply(instruction:/,/^    }/p' Editroom/Engine/CourseTopics.swift
cat <<'SWIFT'
}
@main struct Test {
    static func main() async throws {
        let endpoint = URL(string:"https://example.invalid")!
        for editor in [OnlineEditor.openai,.gemini,.qwen,.deepseek,.doubao,.grok] {
            let valid = editor == .openai
                ? #"{"output":[{"content":[{"text":"{\"ok\":true}"}]}]}"#
                : #"{"choices":[{"message":{"content":"{\"ok\":true}"}}]}"#
            for (code,json,errorPart) in [(200,valid,""),(200,"{}","格式"),(200,"invalid","格式"),
                                          (403,"","认证"),(429,"","额度"),(502,"","502"),(504,"","超时"),(0,"","超时")] {
                let topics = Topics(session:MockSession(code:code,json:json))
                do {
                    let data = try await topics.reply(instruction:"审题",prompt:"测试",schema:[:],
                        with:.online(editor,"selected-model",endpoint,"mock"),headline:true)
                    precondition(errorPart.isEmpty && String(decoding:data,as:UTF8.self) == #"{"ok":true}"#)
                } catch let error as URLError {
                    precondition(error.code == .timedOut && errorPart == "超时")
                } catch {
                    precondition(!errorPart.isEmpty && error.localizedDescription.contains(errorPart),error.localizedDescription)
                }
            }
            print("PASS",editor,"model ID, response, malformed, HTTP 403/429/502/504, timeout")
        }
    }
}
SWIFT
} > "$d/HTTP.swift"
swiftc -parse-as-library "$d/HTTP.swift" -o "$d/test"
"$d/test"
