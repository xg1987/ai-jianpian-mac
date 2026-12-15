import Foundation

/// The selected words and their original-source times travel together.
struct CourseExcerpt: Codable, Equatable {
    let assetID: UUID
    let time: ClosedRange<Double>
    let text: String
    var topic: String? = nil
    var selectionAngle: String? = nil

    var timeLabel: String {
        func stamp(_ t: Double) -> String {
            let cs = Int((max(0, t) * 100).rounded())
            return String(format: "%02d:%02d:%02d.%02d", cs / 360000, cs / 6000 % 60, cs / 100 % 60, cs % 100)
        }
        return stamp(time.lowerBound) + " – " + stamp(time.upperBound)
    }

    func containsMedia(in draft: Project) -> Bool {
        let tolerance = 1 / max(draft.fps, 1) + 0.00001
        return draft.clips.allSatisfy { clip in
            if clip.assetID != assetID, clip.kind == .video || (clip.kind == .audio && draft.asset(clip.assetID)?.kind == .video) { return false }
            guard clip.assetID == assetID, clip.kind == .audio || clip.kind == .video else { return true }
            return clip.sourceStart >= time.lowerBound - tolerance && clip.sourceStart + clip.sourceLength <= time.upperBound + tolerance
        }
    }

    func containsSpeech(in draft: Project) -> Bool {
        let source = draft.clips.filter { $0.assetID == assetID }
        return containsMedia(in: draft) && source.contains { $0.kind == .audio } &&
            (draft.asset(assetID)?.kind != .video || source.contains { $0.kind == .video })
    }
}

@MainActor
extension EditorModel {
    var editingExcerpt: CourseExcerpt? { courseExcerpt ?? project.courseSelection }

    func openReadingPanel() {
        guard project.readingSource != nil else { return }
        if magicPlacement == .window { MagicPanelWindow.shared.close() }
        magicPlacement = .hidden
        showsCourseTranscript = true
    }

    func prepareCourseEdit(_ excerpt: CourseExcerpt) {
        guard let source = project.readingSource, source.id == excerpt.assetID, excerpt.time.upperBound > excerpt.time.lowerBound else { return }
        pause()
        previewOriginal(source)
        seekViewer(to: excerpt.time.lowerBound)
        courseExcerpt = excerpt
        showsCourseTranscript = false
        magicPlacement = .sidebar
    }

    func clips(for excerpt: CourseExcerpt) -> [Clip] {
        guard let asset = project.readingSource, asset.id == excerpt.assetID,
              let video = project.videoTracks.first, let audio = project.audioTracks.first else { return [] }
        let fps = project.fps
        let start = max(0, floor(excerpt.time.lowerBound * fps) / fps)
        let end = min(floor(asset.duration * fps), ceil(excerpt.time.upperBound * fps)) / fps
        guard end > start else { return [] }
        return makeClips(.asset(asset.id), at: 0, videoTrack: video.id, audioTrack: audio.id).map {
            var clip = $0
            clip.sourceStart = start
            clip.duration = end - start
            return clip
        }
    }
}
