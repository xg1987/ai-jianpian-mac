#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cat > "$dir/check.swift" <<'SWIFT'
import Foundation
typealias CaptionStyle = String
let suite = "test.automation."+UUID().uuidString
let defaults = UserDefaults(suiteName:suite)!
defer { defaults.removePersistentDomain(forName:suite) }
enum Kind { case audio }
struct Clip { let kind = Kind.audio, assetID = 1, duration = 30.0 }
struct Asset { let kind = Kind.audio;let name:String }
struct Cover { let title:String;let headlinePlan:Plan? }
struct Plan { let picks:[Pick] }
struct Pick { let title:String;let angle:String }
struct Caption { let style:String }
struct Selection { let selectionAngle:String }
struct Project {
    let duration:Double
    let bed:String
    let clips = [Clip()]
    func asset(_ id:Int) -> Asset? { Asset(name:bed) }
    let captions:Caption? = Caption(style:"宋体")
    let firstFrameCover:Cover? = Cover(title:"测试",headlinePlan:Plan(picks:[Pick(title:"测试",angle:"提问")]))
    let courseSelection:Selection? = Selection(selectionAngle:"悬念提问")
}
SWIFT
sed -n '/^struct ClassroomDefaults: Codable {/,/^}/p' Editroom/Engine/CourseTopics.swift | sed 's/UserDefaults.standard/defaults/g' >> "$dir/check.swift"
cat >> "$dir/check.swift" <<'SWIFT'
typealias Learner = ClassroomDefaults
let sample = Project(duration:50,bed:"A")
Learner.remember(sample,token:"0")
precondition(Learner.samples.isEmpty)
defaults.set(true,forKey:Learner.enabledKey)
for i in 0...62 { Learner.remember(sample,token:String(i)) }
for _ in 0..<5 { Learner.remember(Project(duration:300,bed:"B"),token:"62",accent:"bell") }
precondition(Learner.samples.count == 60 && Learner.samples.first?.token == "3")
precondition(Learner.samples.last?.settings.bed == "B" && Learner.samples.last?.accent == "bell")
let archived = try JSONDecoder().decode([Learner.Sample].self,from:defaults.data(forKey:Learner.samplesKey)!)
precondition(archived.last?.accent == "bell" && archived.first?.accent == nil)
let oldEntry = try JSONDecoder().decode(Learner.Sample.self,from:Data(#"{"token":"legacy","settings":{"bed":"A","seconds":50}}"#.utf8))
precondition(oldEntry.accent == nil && oldEntry.settings.bed == "A")
precondition(Learner.current?.bed == "A" && Learner.current?.seconds == 50)
precondition(Learner.current?.angle == "提问" && Learner.current?.style == "宋体")
defaults.set(false,forKey:Learner.enabledKey)
precondition(Learner.current == nil)
print("PASS: opt-in, persisted 60 distinct samples, same-cut overwrite, learned style/angle/music/duration")
SWIFT
swift "$dir/check.swift"
