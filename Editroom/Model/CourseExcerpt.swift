import Foundation

/// The selected words and their original-source times travel together.
struct CourseExcerpt: Codable, Equatable {
    let assetID: UUID
    let time: ClosedRange<Double>
    let text: String
    var topic: String? = nil
    var selectionTheme:String? = nil
    var selectionAngle: String? = nil
    // Orientation only. The reviewer receives the actual cut without this hint.
    var editorialIntent:String? = nil
    // Carry the review across the transcript → editor boundary. Old projects omit these keys.
    var reviewIssue: String? = nil
    var originalWindow: ClosedRange<Double>? = nil
    var reviewPassed: Bool? = nil
    var sections:[ClosedRange<Double>]? = nil
    var reviewMode: ReviewMode? = nil
    var reviewedQuestion: ReviewedQuestion? = nil
    var work: CourseWorkPlan? = nil
    // Temporary assemblies do not have a signed-off work plan yet.
    var trialLeads:[Double:Double]? = nil

    func captionBoundary(for clip:Clip, fps:Double) -> Double? {
        guard clip.assetID == assetID, (10...240).contains(fps) else { return nil }
        if let work {
            guard work.fps == fps else { return nil }
            return work.parts.first {
                ($0.leadFrames ?? 0) > 0 && abs($0.mediaStart(fps)-clip.sourceStart) < 0.00001
            }?.start
        }
        return trialLeads?[clip.sourceStart]
    }
    enum ReviewMode: String, Codable { case transcript, audiovisual, manual, pending }

    mutating func markReview(_ mode:ReviewMode, issue:String? = nil) {
        reviewMode = mode
        reviewPassed = mode != .pending
        reviewIssue = issue
    }

    func isEditoriallyComplete(in draft: Project) -> Bool {
        guard reviewMode != .pending, reviewPassed != false, containsSpeech(in:draft) else { return false }
        guard selectionAngle != nil || reviewIssue != nil else { return true }
        let voice = draft.clips.filter { $0.assetID == assetID && $0.kind == .audio && $0.playsSource }
        let span = (voice.map(\.end).max() ?? 0) - (voice.map(\.start).min() ?? 0)
        return (work?.jointReview == true ? span.isFinite && span > 0 : span >= LessonLength.minimum) && (reviewIssue == nil || reviewPassed == true)
    }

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
            if let work, work.fps == draft.fps, work.fps > 0, work.parts.contains(where:{ ($0.leadFrames ?? 0) > 0 }) {
                return work.parts.contains { part in
                    let lead = Double(part.leadFrames ?? 0)/work.fps
                    return lead >= 0 && lead <= 0.24 &&
                        clip.sourceStart >= part.mediaStart(work.fps)-0.00001 &&
                        clip.sourceStart+clip.sourceLength <= part.end+tolerance
                }
            }
            return (sections ?? [time]).contains {
                clip.sourceStart >= $0.lowerBound - tolerance && clip.sourceStart + clip.sourceLength <= $0.upperBound + tolerance
            }
        }
    }

    /// Start a new selection on the private copy. Timeline-relative cues and cover
    /// images belong to the old cut. Keep the original project intact for undo.
    func install(_ clips: [Clip], in draft: inout Project) {
        if draft.courseSelection?.assetID != assetID || draft.courseSelection?.time != time {
            draft.firstFrameCover = nil
            draft.pendingHeadline = nil
            draft.removeCaptionTrack(preservingCorrectionsFor:assetID)
        }
        draft.clips = clips
        draft.courseSelection = self
    }

    /// Match source time across every overlapping piece. An independent audio
    /// split may have new link IDs, and a crossfade may overlap another piece.
    static func hasSpeechCoverage(for video: Clip, audio: [Clip], fps: Double) -> Bool {
        let tolerance = 1 / max(1, fps) + 0.00001
        var covered = video.start
        for voice in audio.sorted(by: { $0.start < $1.start }) where voice.assetID == video.assetID {
            let start = max(video.start, voice.start), end = min(video.end, voice.end)
            guard end > start, end > covered, voice.kind == .audio, voice.playsSource,
                  !voice.isReversed, voice.gainDB > -60 else { continue }
            guard start <= covered + tolerance else { break }
            let aligned = [start, (start + end) / 2, end].allSatisfy { t in
                abs(video.sourceTime(at: t) - voice.sourceTime(at: t)) <= tolerance
            }
            guard aligned else { continue }
            covered = end
            if covered >= video.end - tolerance { return true }
        }
        return false
    }

    func containsSpeech(in draft: Project) -> Bool {
        guard containsMedia(in: draft), let asset = draft.asset(assetID) else { return false }
        let source = draft.clips.filter { $0.assetID == assetID }
        let audio = source.filter { clip in
            guard clip.kind == .audio, clip.playsSource, !clip.isReversed, clip.duration > 0,
                  let track = draft.track(clip.trackID), draft.isAudible(track) else { return false }
            return clip.gainDB > -60 && track.gainDB > -60 && clip.gainDB + track.gainDB > -60
        }
        guard !audio.isEmpty else { return false }
        if asset.kind != .video { return true }
        let videos = source.filter { $0.kind == .video && draft.track($0.trackID)?.hidden == false }
        return !videos.isEmpty && videos.allSatisfy {
            Self.hasSpeechCoverage(for: $0, audio: audio, fps: draft.fps)
        }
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
