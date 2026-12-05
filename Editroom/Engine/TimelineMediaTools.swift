import AVFoundation
import CoreImage
import Foundation

struct SourceFraming: Codable, Hashable {
    var mirror = false
    var turns = 0
    var left = 0.0
    var right = 0.0
    var top = 0.0
    var bottom = 0.0

    func apply(to input: CIImage, canvas: CGSize) -> CIImage {
        let r = input.extent
        let crop = CGRect(x: r.minX + r.width * left, y: r.minY + r.height * bottom,
                          width: r.width * (1 - left - right), height: r.height * (1 - top - bottom))
        guard crop.width > 0, crop.height > 0 else { return input }
        var image = input.cropped(to: crop)
        if mirror { image = image.oriented(.upMirrored) }
        for _ in 0..<(max(0, turns) % 4) { image = image.oriented(.right) }
        let e = image.extent
        let scale = min(canvas.width / e.width, canvas.height / e.height)
        return image.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
            tx: canvas.width / 2 - scale * e.midX, ty: canvas.height / 2 - scale * e.midY))
    }
}

enum ShotDetector {
    static func cuts(url: URL, from: Double, length: Double) async throws -> [Double] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 60000),
                                      duration: CMTime(seconds: length, preferredTimescale: 60000))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        defer { reader.cancelReading() }
        var last = [UInt8](), result = [Double]()
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { continue }
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            guard let ptr = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { continue }
            let h = CVPixelBufferGetHeight(pb), w = CVPixelBufferGetWidth(pb), stride = CVPixelBufferGetBytesPerRow(pb)
            var current = [UInt8]()
            current.reserveCapacity(16 * 9 * 3)
            for row in 0..<9 {
                for col in 0..<16 {
                    let i = ((2 * row + 1) * h / 18) * stride + ((2 * col + 1) * w / 32) * 4
                    current.append(ptr[i])
                    current.append(ptr[i+1])
                    current.append(ptr[i+2])
                }
            }
            if current.count == last.count {
                let difference = zip(current,last).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
                if difference > 34 * current.count && t - (result.last ?? from) > 0.35 { result.append(t) }
            }
            last = current
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return result
    }
}

extension EditorModel {
    var toolbarClip: Clip? {
        let chosen = project.clips.filter { selection.contains($0.id) }
        let visuals = chosen.filter { $0.isTransformable }
        let target = visuals.count == 1 && chosen.allSatisfy({ $0.id == visuals[0].id || ($0.linkID != nil && $0.linkID == visuals[0].linkID) }) ? visuals.first : (chosen.count == 1 ? chosen.first : nil)
        return target.flatMap { project.isLocked($0.trackID) ? nil : $0 }
    }

    func setFraming(_ id: UUID, _ change: (inout SourceFraming) -> Void) {
        mutate { p in
            guard let i = p.index(of: id), p.clips[i].isTransformable, !p.isLocked(p.clips[i].trackID) else { return }
            var framing = p.clips[i].framing ?? SourceFraming()
            change(&framing)
            p.clips[i].framing = framing == SourceFraming() ? nil : framing
        }
    }

    func sourceRange(_ c: Clip) -> ClosedRange<Double> {
        let clips = project.clips.filter { project.linked([c.id]).contains($0.id) && $0.playsSource }
        let left = clips.map { -$0.sourceStart }.max() ?? 0
        let right = clips.map { (project.sourceLimit($0) ?? $0.sourceTime(at: $0.end)) - $0.sourceTime(at: $0.end) }.min() ?? 0
        return max(0,c.sourceStart + left)...max(c.sourceStart,c.sourceStart + right)
    }

    func slip(_ c: Clip, to start: Double) {
        let targets = project.linked([c.id])
        guard project.clip(c.id) == c, sourceRange(c).contains(start),
              targets == project.unlocked(targets) else { return }
        let delta = start - c.sourceStart
        mutate { p in
            for i in p.clips.indices where targets.contains(p.clips[i].id) { p.clips[i].sourceStart += delta }
        }
    }

    func markBeats(_ c: Clip) -> Int {
        guard let wf = media.waveform(c) else { return 0 }
        let step = wf.peaksPerSecond
        let lo = max(1,Int(c.sourceStart * step)), hi = min(wf.rms.count - 1,Int(c.sourceTime(at: c.end) * step))
        guard hi > lo else { return 0 }
        var marks = [Marker](), level = Double(wf.rms[lo-1])
        for i in lo..<hi {
            let v = Double(wf.rms[i])
            let t = project.snapFrame(c.start + c.timelineSpan(from: c.sourceStart, to: Double(i) / step))
            if v > max(0.025,level * 1.45), v >= Double(wf.rms[i+1]), t - (marks.last?.time ?? -1) >= 0.25,
               !project.markerList.contains(where: { abs($0.time-t) < 0.5/project.fps }) {
                marks.append(Marker(time: t, name: "节拍", tint: .blue))
            }
            level += (v - level) * 0.15
        }
        if !marks.isEmpty { mutate { $0.markers = ($0.markers ?? []) + marks } }
        return marks.count
    }

    func splitShots(_ c: Clip) async throws -> Int {
        guard let id = c.assetID, let asset = project.asset(id) else { return 0 }
        let length = c.sourceLength
        let from = c.playsBackwards ? asset.duration-c.sourceStart-length : c.sourceStart
        let times = try await ShotDetector.cuts(url: asset.url, from: max(0,from), length: length)
        guard project.clip(c.id) == c, project.asset(id)?.url == asset.url,
              project.linked([c.id]) == project.unlocked(project.linked([c.id])) else { return 0 }
        let cuts = Set(times.map { project.snapFrame(c.start + c.timelineSpan(from: c.sourceStart, to: c.playsBackwards ? asset.duration-$0 : $0)) })
            .filter { $0 > c.start + 0.5/project.fps && $0 < c.end - 0.5/project.fps }.sorted(by: >)
        if !cuts.isEmpty {
            mutate { p in for t in cuts { p.split(ids: p.linked([c.id]), at: t) } }
        }
        return cuts.count
    }
}

extension EditorModel {
    private func toolbarTrimTargets(at cut: Double) -> Set<UUID> {
        let epsilon = 0.5 / project.fps
        let under = project.clips.filter { $0.start + epsilon < cut && cut < $0.end - epsilon && !project.isLocked($0.trackID) }
        let selected = under.filter { selection.contains($0.id) }
        return project.unlocked(Set((selected.isEmpty ? under : selected).map(\.id)))
    }

    func canToolbarTrim(head: Bool) -> Bool {
        let cut = project.snapFrame(playhead)
        let epsilon = 0.5 / project.fps
        return toolbarTrimTargets(at: cut).contains { id in
            guard let c = project.clip(id) else { return false }
            return c.start + epsilon < cut && cut < c.end - epsilon
        }
    }

    func toolbarTrim(head: Bool) {
        let original = project
        let cut = original.snapFrame(playhead)
        let targets = toolbarTrimTargets(at: cut)
        guard !targets.isEmpty else { return }
        let main = original.videoTracks.first?.id
        let mainClip = original.clips.first { targets.contains($0.id) && $0.trackID == main && $0.start < cut && cut < $0.end }
        mutate { p in
            for i in p.clips.indices where targets.contains(p.clips[i].id) && p.clips[i].start < cut && cut < p.clips[i].end {
                if head { p.clips[i].trimHead(to: cut) } else { p.clips[i].trimTail(to: cut) }
                if let link = p.clips[i].linkID, p.clips.contains(where: { $0.linkID == link && !targets.contains($0.id) }) {
                    p.clips[i].linkID = nil
                }
            }
            p.pruneOrphanLinks()
            if mainMagnet {
                p.arrangePrimary(after: original, edited: targets, magnetic: true, follow: followMain, categories: followCategories)
            }
        }
        if head, mainMagnet, let c = mainClip, let after = project.clip(c.id) { seek(to: after.start) }
    }
}
