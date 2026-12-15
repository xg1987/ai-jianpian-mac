import Foundation

/// Compare the rendered caption intervals with the timed speech for each occurrence.
/// The source transcript, not the already laid out lines, tells us if any words vanished.
enum CaptionSpeechAudit {
    struct Gap {
        let start: Double
        var text: String
    }
    struct Result {
        var checked = 0
        var gaps: [Gap] = []
    }

    static func check(_ project: Project, lines: [CaptionBlock], transcript: (UUID) -> Transcript?) -> Result {
        var result = Result()
        let tolerance = 1 / max(1, project.fps)
        func checkPass(_ p:Project, id:UUID?) {
            guard let track = p.captions, !track.hidden else { return }
            let visible = lines.filter { $0.passID == id && !$0.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
            let byClip = Dictionary(grouping:visible, by: \.clipID)
            let manual = visible.filter { $0.words.first?.covers.isEmpty == true }
            for clip in CaptionLayout.continuousSources(p.captionedClips) {
                guard let audio = p.track(clip.trackID), p.isAudible(audio),
                      audio.gainDB > -60, audio.gainDB + clip.gainDB > -60,
                      let asset = clip.assetID, let script = track.recognition?[asset] ?? transcript(asset) else { continue }
                // A repeated source may be covered in the outro but missing in the hook.
                // A clipped display range also counts as a gap even if its source keys survive.
                var bySource: [Double:[CaptionBlock]] = [:]
                for line in byClip[clip.id] ?? [] {
                    for key in line.covered { bySource[key, default:[]].append(line) }
                }
                let lo = clip.sourceStart, hi = lo + clip.sourceLength
                var gap: Gap?
                func flush() {
                    if let gap { result.gaps.append(gap) }
                    gap = nil
                }
                for word in script.words {
                    let middle = (word.start + word.end) / 2
                    guard middle >= lo, middle < hi, word.end > word.start,
                          word.text.contains(where:{ $0.isLetter || $0.isNumber }) else { continue }
                    let t = clip.start + clip.timelineSpan(from:lo, to:middle)
                    result.checked += 1
                    func displayed(_ block:CaptionBlock) -> Bool {
                        block.start <= t + tolerance && block.end >= t - tolerance
                    }
                    if bySource[word.start]?.contains(where:displayed) == true
                        || manual.contains(where:displayed) {
                        flush()
                    } else if gap == nil {
                        let start = clip.start + clip.timelineSpan(from:lo, to:max(lo,word.start))
                        gap = Gap(start:start, text:word.text)
                    } else if let prior = gap?.text, prior.count < 24 {
                        gap?.text += (ChineseCaptions.needsSpace(prior,word.text) ? " " : "") + word.text
                    }
                }
                flush()
            }
        }
        checkPass(project, id:nil)
        for pass in project.savedCaptionTracks ?? [] where !pass.track.hidden {
            checkPass(project.captionProject(for:pass), id:pass.id)
        }
        result.gaps.sort { $0.start < $1.start }
        return result
    }
}
