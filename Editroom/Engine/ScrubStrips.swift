import AVFoundation
import CoreImage
import ImageIO

/// Sparse frames from wide sweeps across a Media thumbnail. Remember exact positions
/// the pointer visited instead of sampling a fixed number of pictures across the file.
@MainActor
final class ScrubStrips {
    private weak var source: MediaRuntime?
    private let frames = NSCache<NSNumber, NSData>()
    private let queue = DispatchQueue(label: "editroom.hover-cache", qos: .utility)

    init() {
        frames.totalCostLimit = 48 * 1024 * 1024
        frames.countLimit = 320
    }

    func image(for runtime: MediaRuntime, at time: Double) -> CIImage? {
        guard source === runtime,
              let data = frames.object(forKey: NSNumber(value: CompositionBuilder.time(time).value)) else { return nil }
        return CIImage(data: data as Data, options: [.colorSpace: NSNull()])
    }

    func remember(_ frame: CGImage, for runtime: MediaRuntime, at time: Double) {
        // Transparent and wide-gamut sources must keep their original rendering.
        guard !runtime.hasAlpha, runtime.sourceColor.isStandard else { return }
        if source !== runtime {
            source = runtime
            frames.removeAllObjects()
        }
        let key = CompositionBuilder.time(time).value
        queue.async { [weak self, weak runtime] in
            let image = CIImage(cgImage: frame, options: [.colorSpace: NSNull()])
            guard let data = TimelineCompositor.context.jpegRepresentation(of: image, colorSpace: MediaStore.rec709, options: [
                CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.85
            ]) else { return }
            DispatchQueue.main.async {
                guard let self, let runtime, self.source === runtime else { return }
                self.frames.setObject(data as NSData, forKey: NSNumber(value: key), cost: data.count)
            }
        }
    }
}
