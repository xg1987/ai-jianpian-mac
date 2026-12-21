import Foundation
import CoreGraphics
import CoreImage

/// A source picture sits above the timeline, so hovering works even before a clip is
/// added and never takes the player's output away from a playing or skimmed edit.
@MainActor
final class SourcePreviewState: ObservableObject {
    struct Current {
        let asset: MediaAsset
        let time: Double
        let image: CGImage?
        /// "In" or "Out" while a clip's edge is being trimmed.
        var note: String? = nil
    }

    @Published private(set) var current: Current?
    private(set) var waitingForTimelineFrame = false

    private struct Request {
        let sequence: Int
        let asset: MediaAsset
        let time: Double
        let note: String?
        let thumbnail: ((CGImage) -> Void)?
        var prefetch = false
    }

    private var hoverOwner: UUID?
    private var latest: Request?
    private var sequence = 0
    private var completed = 0
    private var readers: [Int?] = [nil, nil]
    private var pending: (Request, CGImage)?
    private var direction = 0
    private let strips = ScrubStrips()
    private let renderQueue = DispatchQueue(label: "editroom.source-preview", qos: .userInteractive)

    /// Publish the same picture and its own source time to the tile and the viewer together.
    func hover(_ asset: MediaAsset, at time: Double, media: MediaStore, owner: UUID,
               thumbnail: @escaping (CGImage) -> Void) {
        if hoverOwner != owner || latest?.asset.id != asset.id {
            endFetch()
            hoverOwner = owner
        }
        if let last = latest {
            guard last.time != time else { return }
            let step = time > last.time ? 1 : -1
            if direction != 0 && step != direction {
                // A late frame travelling in the old direction would make the picture jump back.
                readers = [nil, nil]
                pending = nil
            }
            direction = step
        }
        sequence += 1
        // Crossing many seconds per event needs individual pictures. Only warm
        // whole pages while exploring a nearby stretch of the recording.
        let nearby = latest.map { abs($0.time - time) < 0.5 } ?? false
        let request = Request(sequence: sequence, asset: asset, time: time, note: nil, thumbnail: thumbnail, prefetch: nearby)
        latest = request
        // File reads can take longer than a display tick. A superseded frame may
        // advance a moving preview, but must never flash after the pointer stops.
        if let (previous, image) = pending {
            pending = nil
            present(previous, image)
        }
        fetch(request, media: media)
    }

    func endHover(owner: UUID? = nil) {
        guard let active = hoverOwner, owner == nil || owner == active else { return }
        clear()
    }

    /// A trim without a cached frame uses the same coalesced file reads.
    func show(_ asset: MediaAsset, at time: Double, media: MediaStore, note: String? = nil) {
        if hoverOwner != nil || latest?.asset.id != asset.id || latest?.note != note { endFetch() }
        sequence += 1
        let request = Request(sequence: sequence, asset: asset, time: time, note: note, thumbnail: nil)
        latest = request
        fetch(request, media: media)
    }

    private func present(_ request: Request, _ image: CGImage) {
        current = Current(asset: request.asset, time: request.time, image: image, note: request.note)
        request.thumbnail?(image)
    }

    private func fetch(_ request: Request, media: MediaStore) {
        guard request.sequence > completed, !readers.contains(request.sequence),
              let slot = readers.firstIndex(of: nil) else { return }
        readers[slot] = request.sequence
        let complete: @MainActor (CGImage?) -> Void = { [weak self, weak media] image in
            guard let self, self.readers[slot] == request.sequence else { return }
            self.readers[slot] = nil
            guard let latest = self.latest, request.sequence > self.completed else { return }
            self.completed = request.sequence
            if latest.sequence == request.sequence {
                self.pending = nil
                if let image { self.present(request, image) }
                else { self.latest = nil }
            } else {
                if let image {
                    if request.note == nil { self.pending = (request, image) }
                    else { self.present(request, image) }
                }
                if let media { self.fetch(latest, media: media) }
            }
        }
        let id = request.asset.id
        guard request.note == nil, let rt = media.runtimes[id] else {
            media.viewerFrame(asset: id, time: request.time, secondReader: slot == 1, completion: complete)
            return
        }
        // Page frames are in source orientation. File reads and their sparse
        // cache already have the track's display transform applied.
        let page = media.scrubCache.image(id, at: request.time, prefetch: request.prefetch)
        let oriented = page.map { rt.orientation == .up ? $0 : $0.oriented(rt.orientation) }
        if let image = oriented ?? strips.image(for: rt, at: request.time) {
            renderQueue.async { [weak rt, weak media] in
                let frame = TimelineCompositor.context.createCGImage(image, from: image.extent,
                                                                      format: .RGBA8, colorSpace: MediaStore.rec709)
                DispatchQueue.main.async {
                    complete(rt != nil && media?.runtimes[id] === rt ? frame : nil)
                }
            }
        } else {
            media.viewerFrame(asset: id, time: request.time, secondReader: slot == 1) { [weak self, weak rt] image in
                if let self, let rt, let image, !request.prefetch, self.readers[slot] == request.sequence {
                    self.strips.remember(image, for: rt, at: request.time)
                }
                complete(image)
            }
        }
    }

    private func endFetch() {
        waitingForTimelineFrame = false
        readers = [nil, nil]
        latest = nil
        pending = nil
        direction = 0
        hoverOwner = nil
    }

    /// Just the overlay's time, with no picture of its own: the viewer underneath is showing the frame.
    func label(_ asset: MediaAsset, at time: Double, note: String) {
        endFetch()
        current = Current(asset: asset, time: time, image: nil, note: note)
    }

    /// Shows a frame that has already been fetched.
    func show(_ asset: MediaAsset, at time: Double, image: CGImage) {
        endFetch()
        current = Current(asset: asset, time: time, image: image)
    }

    /// A file-decoded trim covers the player with an image. Cancel pending reads
    /// immediately, but don't uncover an old picture while playback catches up.
    func endTrim(playing: Bool) {
        guard playing, current?.note != nil, current?.image != nil else { return clear() }
        endFetch()
        waitingForTimelineFrame = true
    }

    func clear() {
        endFetch()
        if current != nil { current = nil }
    }
}
