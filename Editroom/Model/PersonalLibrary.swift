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
        var theme: String?
        var localURL: URL?
        var resource: String?
        var cloudTitle: String? = nil
        var key: String { "song-" + id }
        var isNarrationMusic: Bool { group == "音乐" && theme == "口播配乐" }
        var displayName: String {
            if let cloudTitle { return cloudTitle }
            guard localURL != nil else { return name }
            return name.replacingOccurrences(of: #"^\d{2}\s+"#, with: "", options: .regularExpression)
        }
    }
    static let shared = PersonalLibrary()
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AIJianpianMac/PersonalLibrary")
    @Published private(set) var items: Collection
    @Published var problem: String?
    @Published private(set) var playing: String?
    private var player: AVAudioPlayer?
    private var previewID: String?
    private var playbackID = UUID()
    private let artworkCache = NSCache<NSURL, NSImage>()
    private let file = folder.appendingPathComponent("收藏.json")
    private let audioFolder = Bundle.main.resourceURL!.appendingPathComponent("AudioLibrary")
    let recordings: [Recording]

    private init() {
        let folder = audioFolder
        let catalog = (try? JSONDecoder().decode([Recording].self, from: Data(contentsOf: folder.appendingPathComponent("catalog.json")))) ?? []
        let bundled = catalog.map { entry in
            var item = entry
            if let resource = item.resource { item.localURL = folder.appendingPathComponent(resource) }
            return item
        }
        let personal = Self.narrationMusic()
        let personalIDs = Set(personal.map(\.id))
        let bundledMusic = bundled.filter { $0.isNarrationMusic && !personalIDs.contains($0.id) }
        let music = (personal + bundledMusic).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        recordings = music + bundled.filter { !$0.isNarrationMusic }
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

    private static func narrationMusic() -> [Recording] {
        let directory = folder.appendingPathComponent("口播配乐", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { url in
                guard ["m4a", "mp3", "wav", "aif", "aiff", "caf"].contains(url.pathExtension.lowercased()) else { return nil }
                let seconds = AVURLAsset(url: url).duration.seconds
                guard seconds.isFinite, seconds > 0 else { return nil }
                return Recording(id: "personal-" + url.lastPathComponent, name: url.deletingPathExtension().lastPathComponent,
                                 group: "音乐", seconds: seconds, theme: "口播配乐", localURL: url)
            }
    }

    private func audioURL(for recording: Recording) -> URL {
        recording.localURL ?? audioFolder.appendingPathComponent(recording.id + ".mp3")
    }

    func artwork(for recording: Recording) -> NSImage? {
        guard let url = recording.localURL?.deletingPathExtension().appendingPathExtension("jpg") else { return nil }
        if let cached = artworkCache.object(forKey: url as NSURL) { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        artworkCache.setObject(image, forKey: url as NSURL)
        return image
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
        if playing == r.id {
            player?.pause()
            playbackID = UUID()
            playing = nil
            return
        }
        do {
            if previewID != r.id {
                stop()
                player = try AVAudioPlayer(contentsOf: audioURL(for: r))
                previewID = r.id
            }
            guard let sound = player, sound.play() else { stop(); return }
            playing = r.id
            let token = playbackID
            let remaining = max(0, sound.duration - sound.currentTime)
            Task {
                try? await Task.sleep(for: .seconds(remaining + 0.1))
                if playbackID == token { stop() }
            }
        } catch { problem = error.localizedDescription }
    }
    func stop() { playbackID = UUID(); player?.stop(); player = nil; playing = nil; previewID = nil }

    func timelineURL(for r: Recording) throws -> URL {
        let source = audioURL(for: r)
        let dir = Self.folder.appendingPathComponent("音频文件")
        let dest = dir.appendingPathComponent(r.cloudTitle == nil ? r.name : r.id).appendingPathExtension(source.pathExtension)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.copyItem(at: source, to: dest) }
        return dest
    }

    func add(_ r: Recording, to model: EditorModel) {
        do {
            let dest = try timelineURL(for: r)
            func insert(_ asset: MediaAsset) {
                let count = model.project.clips.count
                model.addAtPlayhead(.asset(asset.id))
                if r.cloudTitle != nil && model.project.clips.count > count { SoundLibrary.shared.used([r.id]) }
            }
            if let existing = model.project.assets.first(where: { $0.path == dest.path }) {
                insert(existing)
                return
            }
            model.importFiles([dest], offerMatch: false) { assets in
                if let asset = assets.first { insert(asset) }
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
