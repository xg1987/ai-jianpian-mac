import AVFoundation
import Vision
import CoreImage

/// Source-time samples survive timeline moves and trims. Vision and Core Image use a bottom-left origin.
struct TeacherFollow: Hashable, Codable {
    struct Sample: Hashable, Codable {
        var time: Double
        var x: Double
        var y: Double
    }
    var samples: [Sample]
    var faceWidth: Double

    func center(at time: Double) -> CGPoint? {
        guard let first = samples.first else { return nil }
        var low = 0, high = samples.count
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        let a = low == 0 ? first : samples[low - 1]
        let b = low < samples.count ? samples[low] : a
        let u = min(1, max(0, (time - a.time) / max(0.0001, b.time - a.time)))
        return CGPoint(x: a.x + (b.x-a.x)*u, y: a.y + (b.y-a.y)*u)
    }

    func framed(_ image: CIImage, time: Double, aspect: CGFloat) -> CIImage {
        guard let center = center(at: time) else { return image }
        let e = image.extent
        let w = min(e.width, e.height * aspect, e.width * max(0.27, faceWidth / 0.175))
        let h = w / aspect
        let x = e.minX + e.width * center.x - w / 2
        let y = e.minY + e.height * center.y - h * 0.61
        return image.cropped(to: CGRect(x: min(e.maxX-w,max(e.minX,x)), y: min(e.maxY-h,max(e.minY,y)), width: w, height: h))
    }
}

enum TeacherTracker {
    struct Seed {
        let image: CGImage
        let faces: [CGRect]

        static func detect(_ image: CGImage) throws -> [CGRect] {
            let request = VNDetectFaceRectanglesRequest()
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).map(\.boundingBox).filter { $0.width > 0.025 }
        }
    }

    static func generator(_ url: URL) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: 800, height: 800)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
        return generator
    }

    static func seed(_ url: URL, time: Double) async throws -> Seed {
        let image = try await generator(url).image(at: CMTime(seconds: time, preferredTimescale: 600)).image
        return Seed(image: image, faces: try Seed.detect(image))
    }

    /// Use overlap, predicted position and a face-crop appearance check. On an ambiguous match hold the last frame.
    static func scan(_ url: URL, from start: Double, until end: Double, seed: Seed, face: CGRect,
                     progress: @Sendable (Double) async -> Void) async throws -> TeacherFollow {
        let generator = generator(url)
        func descriptor(_ image: CGImage, _ box: CGRect) throws -> VNFeaturePrintObservation? {
            let request = VNGenerateImageFeaturePrintRequest()
            request.regionOfInterest = box
            try VNImageRequestHandler(cgImage: image).perform([request])
            return request.results?.first as? VNFeaturePrintObservation
        }
        let original = try descriptor(seed.image, face)
        var anchor = face
        var samples = [TeacherFollow.Sample]()
        var misses = 0
        var matches = 0
        var smoothed = CGPoint(x: face.midX, y: face.midY)
        let step = 0.20
        for i in 0..<max(1,Int(ceil((end-start)/step))) {
            try Task.checkCancellation()
            let t = start + Double(i)*step
            var match: CGRect?
            if let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image {
                let boxes = try Seed.detect(image)
                // After a longer loss the teacher can reappear elsewhere. Require a close visual match there.
                let gate = matches == 0 || misses >= 5 ? 1.5 : 0.18
                var scored: [(CGRect, Double)] = []
                for box in boxes {
                    let distance = hypot(box.midX-anchor.midX, box.midY-anchor.midY)
                    guard distance <= gate, box.width > face.width*0.45, box.width < face.width*2.3 else { continue }
                    var appearance: Float = 0
                    guard let original, let other = try descriptor(image, box) else { continue }
                    try original.computeDistance(&appearance, to: other)
                    let searching = misses >= 5 || matches == 0
                    guard appearance < (searching ? 0.65 : 0.90) else { continue }
                    scored.append((box,Double(appearance) + distance * (searching ? 0.1 : 0.7)))
                }
                scored.sort { $0.1 < $1.1 }
                if let best = scored.first, scored.count == 1 || scored[1].1-best.1 > 0.07 { match = best.0 }
            }
            if let box = match {
                let mix = matches == 0 ? 1.0 : 0.76
                smoothed.x += (box.midX-smoothed.x)*mix
                smoothed.y += (box.midY-smoothed.y)*mix
                anchor = box
                if matches == 0 {
                    for i in samples.indices { samples[i].x = smoothed.x; samples[i].y = smoothed.y }
                }
                matches += 1; misses = 0
            } else { misses += 1 }
            samples.append(.init(time:t,x:smoothed.x,y:smoothed.y))
            if i.isMultiple(of:5) { await progress((t-start)/max(step,end-start)) }
        }
        guard matches > 0 else { throw NSError(domain:"TeacherFollow",code:1,userInfo:[NSLocalizedDescriptionKey:"这段画面没有找到所选老师，请选择更清楚的一帧。"]) }
        return TeacherFollow(samples:samples,faceWidth:face.width)
    }
}
