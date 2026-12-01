import AppKit
import AVFoundation
import SwiftUI

@MainActor
final class PersonalLibrary: ObservableObject {
    struct Title: Identifiable, Codable {
        var id: String
        var name: String
        var style: TextStyle
        var duration: Double
    }
    struct Preset: Identifiable, Codable {
        var id: String
        var name: String
        var style: CaptionStyle
    }
    struct Collection: Codable {
        var titles: [Title] = []
        var presets: [Preset] = []
        var defaultPreset: String?
        var fonts: [String] = []
        var favorites: Set<String> = []
    }
    struct Recording: Codable, Identifiable {
        var id: String
        var name: String
        var group: String
        var seconds: Double
        var key: String { "song-" + id }
    }
    static let shared = PersonalLibrary()
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AIJianpianMac/PersonalLibrary")
    @Published private(set) var items: Collection
    @Published var problem: String?
    @Published private(set) var playing: String?
    private var player: AVAudioPlayer?
    private var playbackID = UUID()
    private let file = folder.appendingPathComponent("收藏.json")
    private let audioFolder = Bundle.main.resourceURL!.appendingPathComponent("AudioLibrary")
    let recordings: [Recording]

    private init() {
        recordings = (try? JSONDecoder().decode([Recording].self, from: Data(contentsOf: audioFolder.appendingPathComponent("catalog.json")))) ?? []
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                items = try JSONDecoder().decode(Collection.self, from: Data(contentsOf: file))
            } else {
                let source = Self.folder.appendingPathComponent("旧版收藏.json")
                items = FileManager.default.fileExists(atPath: source.path) ? try Self.readLegacy(source) : Collection()
                if items.presets.isEmpty { items.presets = [Preset(id: "font:", name: "系统宋体", style: CaptionStyle())] }
            }
        } catch { items = Collection(); problem = "读取个人收藏失败：" + error.localizedDescription }
    }

    private static func readLegacy(_ url: URL) throws -> Collection {
        let data = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        let text = data["editor.personalTextMaterials"] as? [String: Any] ?? [:]
        var result = Collection()
        for row in text["titles"] as? [[String: Any]] ?? [] {
            guard let value = row["text"] as? String, let key = row["key"] as? String else { continue }
            let fields = row["style"] as? [String: Any] ?? [:]
            var style = TextStyle()
            style.string = value
            style.size = fields["fontSize"] as? Double ?? 55
            style.fontName = fields["fontName"] as? String ?? ""
            style.bold = (fields["weight"] as? String) == "bold"
            style.outline = TextOutline(width: fields["strokeWidth"] as? Double ?? 4)
            if let anchor = fields["anchor"] as? [String: Double] {
                style.x = anchor["x"] ?? style.x
                style.y = anchor["y"] ?? style.y
            }
            result.titles.append(Title(id: key, name: row["label"] as? String ?? value, style: style, duration: row["duration"] as? Double ?? 3))
        }
        for row in text["presets"] as? [[String: Any]] ?? [] {
            guard let id = row["id"] as? String, let name = row["name"] as? String else { continue }
            var style = CaptionStyle()
            let fields = row["style"] as? [String: Any] ?? [:]
            style.size = fields["fontSize"] as? Double ?? 38
            style.fontName = fields["fontName"] as? String
            result.presets.append(Preset(id: id, name: name, style: style))
        }
        result.defaultPreset = text["defaultId"] as? String ?? result.presets.first?.id
        result.fonts = (data["editor.favoriteFontFaces"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        result.favorites = Set(data["yisy.catalog.favorites"] as? [String] ?? [])
        return result
    }

    func update(_ change: (inout Collection) -> Void) {
        guard problem == nil else { return }
        var next = items
        change(&next)
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            items = next
        } catch { problem = "无法保存收藏：" + error.localizedDescription }
    }
    func toggle(_ key: String) {
        update { if !$0.favorites.insert(key).inserted { $0.favorites.remove(key) } }
    }
    var defaultStyle: CaptionStyle? { items.presets.first { $0.id == items.defaultPreset }?.style }

    func preview(_ r: Recording) {
        let stopping = playing == r.id
        stop()
        guard !stopping else { return }
        do {
            let sound = try AVAudioPlayer(contentsOf: audioFolder.appendingPathComponent(r.id + ".mp3"))
            guard sound.play() else { return }
            player = sound
            playing = r.id
            let token = playbackID
            Task {
                try? await Task.sleep(for: .seconds(sound.duration + 0.1))
                if playbackID == token { stop() }
            }
        } catch { problem = error.localizedDescription }
    }
    func stop() { playbackID = UUID(); player?.stop(); player = nil; playing = nil }

    func add(_ r: Recording, to model: EditorModel) {
        let source = audioFolder.appendingPathComponent(r.id + ".mp3")
        let dir = Self.folder.appendingPathComponent("音频文件")
        let dest = dir.appendingPathComponent(r.name + ".mp3")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.copyItem(at: source, to: dest) }
            if let existing = model.project.assets.first(where: { $0.path == dest.path }) { model.addAtPlayhead(.asset(existing.id)); return }
            model.importFiles([dest], offerMatch: false) { assets in
                if let asset = assets.first { model.addAtPlayhead(.asset(asset.id)) }
            }
        } catch { problem = error.localizedDescription }
    }

    func add(_ title: Title, to model: EditorModel) {
        let duration = max(1 / model.project.fps, title.duration)
        let spot = model.project.firstFreeVideoSpot(from: model.playhead, duration: duration)
        var clip = Clip(trackID: spot?.track ?? TrackToken.newVideo, kind: .text, start: spot?.start ?? model.playhead, duration: duration)
        clip.text = title.style
        model.insert([clip])
    }
}
