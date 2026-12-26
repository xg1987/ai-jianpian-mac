import SwiftUI

extension Transcript {
    struct CorrectionRow:Identifiable {
        let range:Range<Int>
        let text:String
        let start,end:Double
        var id:Int { range.lowerBound }
    }

    var correctionRows:[CorrectionRow] {
        var result = [CorrectionRow]()
        var i = 0
        while i < words.count {
            if words[i].text.isEmpty { i += 1; continue }
            let first = i
            var text = ""
            repeat {
                text += words[i].text
                i += 1
            } while i < words.count && !words[i].text.isEmpty && words[i].start-words[i-1].end < 0.35
                && text.count < 22 && !words[i-1].text.contains(where:{ "。？！!?".contains($0) })
            result.append(.init(range:first..<i,text:text,start:words[first].start,end:words[i-1].end))
        }
        return result
    }

    // Minimum edits preserve the slots of unchanged characters. Insertions
    // share an adjacent token; an erased token keeps its reversible source time.
    private static func correctedSlots(_ input:[String],_ value:String) throws -> [String] {
        let source = Array(input.joined()), target = Array(value)
        guard !source.isEmpty, !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              !value.contains(where: \.isNewline), source.count <= 256, target.count <= source.count+24,
              source.filter(\.isWhitespace) == target.filter(\.isWhitespace) else {
            throw MCPToolError("请保留空格和至少一个字。整句改写请使用时间线字幕。")
        }
        let owners = input.indices.flatMap { Array(repeating:$0,count:input[$0].count) }
        var costs = Array(repeating:Array(0...target.count),count:source.count+1)
        for i in 1...source.count {
            costs[i][0] = i
            for j in 1...target.count {
                let replace = costs[i-1][j-1] + (source[i-1] == target[j-1] ? 0 : 1)
                costs[i][j] = min(replace,costs[i-1][j]+1,costs[i][j-1]+1)
            }
        }
        var slots = Array(repeating:"",count:input.count)
        var i = source.count, j = target.count
        while i > 0 || j > 0 {
            if i > 0 && j > 0 && costs[i][j] == costs[i-1][j-1] + (source[i-1] == target[j-1] ? 0 : 1) {
                i -= 1
                j -= 1
                slots[owners[i]].insert(target[j],at:slots[owners[i]].startIndex)
            } else if i > 0 && costs[i][j] == costs[i-1][j]+1 {
                i -= 1
            } else {
                j -= 1
                let slot = owners[max(0,i-1)]
                slots[slot].insert(target[j],at:slots[slot].startIndex)
            }
        }
        guard slots.joined() == value, zip(input,slots).allSatisfy({ $0.filter(\.isWhitespace) == $1.filter(\.isWhitespace) }) else {
            throw MCPToolError("不能移动空格或跨越字幕边界。")
        }
        return slots
    }

    func manuallyEdited(_ changes:[Int:String]) throws -> Transcript {
        var result = self
        var remaining = changes
        for row in correctionRows {
            guard let value = remaining.removeValue(forKey:row.id) else { continue }
            let slots = try Self.correctedSlots(words[row.range].map(\.text),value)
            for (i,replacement) in zip(row.range,slots) {
                let raw = words[i].text
                if raw == replacement { continue }
                let initial = words[i].originalSpelling ?? raw
                result.words[i].originalSpelling = initial == replacement ? nil : initial
                result.words[i].text = replacement
            }
        }
        guard remaining.isEmpty else { throw MCPToolError("讲稿位置已变化，请重新核对。") }
        return result
    }
}

struct ManualSpeechCorrections:View {
    let script:Transcript
    let course:Bool
    let audition:(Double,Double)->Void
    let apply:(Transcript)throws->Void
    @State private var rows = [Transcript.CorrectionRow]()
    @State private var changes = [Int:String]()
    @State private var search = ""
    @State private var message = ""
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("手动校字").font(.title2.bold())
            Text("点时间听原声，可改字、补字或删多余字。新增字沿用相邻字的时码，原音不变。")
            TextField("搜索原文",text:$search)
            List(rows.filter { search.isEmpty || $0.text.contains(search) }) { row in
                HStack {
                    Button { audition(max(0,row.start-1),row.end+1) } label: {
                        Label(CourseReadingDocument.clock(row.start),systemImage:"play.fill")
                    }.buttonStyle(.borderless)
                    TextField("",text:Binding(get:{ changes[row.id] ?? row.text },set:{ value in
                        changes[row.id] = value == row.text ? nil : value
                    })).textFieldStyle(.roundedBorder)
                    if let value = changes[row.id] {
                        Text("现在 \(value.count) 字").foregroundStyle(.secondary)
                        Button("还原") { changes[row.id] = nil }.buttonStyle(.borderless)
                    }
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Text("已改 \(changes.count) 行")
                Button(course ? "保存并重算选题" : "确认校字并继续") {
                    do { try apply(script.manuallyEdited(changes)) }
                    catch { message = error.localizedDescription }
                }.disabled(changes.isEmpty)
            }
        }.padding(18).frame(width:630,height:510)
        .onAppear { rows = script.correctionRows }
    }
}
