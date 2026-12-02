import CoreImage
import Vision

/// Resolve landmarks in the current source frame, before scaling and before text is composited.
enum ClassroomBeauty {
    static func apply(_ image: CIImage, options: ClassroomBeautySettings, target: CGPoint?, context: CIContext) -> CIImage {
        let extent = image.extent
        guard options.denoise > 0 || options.evenness > 0 || (options.smoothing ?? 0) > 0 || (options.brightening ?? 0) > 0, extent.width >= 24, extent.height >= 24 else { return image }
        let scale = min(1, 512 / max(extent.width, extent.height))
        let small = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let frame = context.createCGImage(small, from: small.extent) else { return image }
        let request = VNDetectFaceLandmarksRequest()
        guard (try? VNImageRequestHandler(cgImage: frame).perform([request])) != nil,
              let faces = request.results else { return image }
        let face: VNFaceObservation?
        if let target {
            let candidates = faces.filter { f in
                let box = f.boundingBox
                return box.insetBy(dx: -box.width * 0.35, dy: -box.height * 0.35).contains(target)
            }
            face = candidates.min { a, b in
                hypot(a.boundingBox.midX-target.x, a.boundingBox.midY-target.y) < hypot(b.boundingBox.midX-target.x, b.boundingBox.midY-target.y)
            }
        } else { face = faces.count == 1 ? faces.first : nil }
        guard let face, let points = face.landmarks, let maskImage = skinMask(points) else { return image }
        let box = CGRect(x: extent.minX + face.boundingBox.minX * extent.width,
                         y: extent.minY + face.boundingBox.minY * extent.height,
                         width: face.boundingBox.width * extent.width, height: face.boundingBox.height * extent.height)
        let mask = CIImage(cgImage: maskImage).transformed(by: CGAffineTransform(scaleX: box.width / 192, y: box.height / 192))
            .transformed(by: CGAffineTransform(translationX: box.minX, y: box.minY))
            .applyingGaussianBlur(sigma: max(0.6, box.width * 0.012))
        var skin = image
        if options.denoise > 0 {
            let clean = image.clampedToExtent().applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.075, "inputSharpness": 0.12])
            let despotted = clean.clampedToExtent().applyingFilter("CIMedianFilter")
            skin = mix(despotted, image, amount: options.denoise)
        }
        if let smoothing = options.smoothing, smoothing > 0 {
            // A separate texture control, masked away from the eyes, eyebrows and mouth below.
            let smooth = skin.clampedToExtent().applyingGaussianBlur(sigma: max(1, box.width * 0.033))
            skin = mix(smooth, skin, amount: smoothing)
        }
        if options.evenness > 0 {
            // Average only skin samples. Hair, lips and the stage backdrop must not tint the cheeks.
            let isolated = skin.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: mask
            ]).cropped(to: box)
            let average = isolated.applyingGaussianBlur(sigma: max(2, box.width * 0.16))
                .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                                                             "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            let chroma = average.applyingFilter("CIColorBlendMode", parameters: [kCIInputBackgroundImageKey: skin])
            // Reduce local blotch contrast while keeping most of the original facial shading.
            let balanced = mix(average, chroma, amount: 42)
            skin = mix(balanced, skin, amount: options.evenness)
        }
        if let brightening = options.brightening, brightening > 0 {
            // Lift midtones continuously from neutral while anchoring black and white.
            skin = skin.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 - 0.42 * min(1, brightening / 100)])
        }
        return skin.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask]).cropped(to: extent)
    }

    private static func mix(_ a: CIImage, _ b: CIImage, amount: Double) -> CIImage {
        b.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: a, kCIInputTimeKey: min(1, max(0, amount / 100))])
    }

    private static func skinMask(_ lm: VNFaceLandmarks2D) -> CGImage? {
        guard let jaw = lm.faceContour, let left = lm.leftEyebrow, let right = lm.rightEyebrow,
              let le = lm.leftEye, let re = lm.rightEye, let lips = lm.outerLips,
              let c = CGContext(data: nil, width: 192, height: 192, bitsPerComponent: 8, bytesPerRow: 192,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        c.setFillColor(gray: 0, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 192, height: 192))
        func path(_ p: [CGPoint]) {
            c.beginPath()
            for (i, v) in p.enumerated() {
                let point = CGPoint(x: 192 * v.x, y: 192 * v.y)
                if i == 0 { c.move(to: point) } else { c.addLine(to: point) }
            }
            c.closePath()
        }
        var contour = jaw.normalizedPoints
        guard let first = contour.first, let last = contour.last else { return nil }
        let forehead = (left.normalizedPoints + right.normalizedPoints).sorted { last.x > first.x ? $0.x > $1.x : $0.x < $1.x }
        contour += forehead.map { CGPoint(x: $0.x, y: min(0.98, $0.y + 0.16)) }
        path(contour); c.setFillColor(gray: 1, alpha: 1); c.fillPath()
        c.setFillColor(gray: 0, alpha: 1); c.setStrokeColor(gray: 0, alpha: 1); c.setLineWidth(13); c.setLineJoin(.round)
        for region in [le, re, left, right, lips] { path(region.normalizedPoints); c.drawPath(using: .fillStroke) }
        return c.makeImage()
    }
}
