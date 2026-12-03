import CoreImage
import VideoToolbox

@available(macOS 26.0, *)
final class ClassroomSuperResolution: @unchecked Sendable {
    static let shared = ClassroomSuperResolution()
    private static let confirmed: Void = {
        if CommandLine.arguments.contains("--selftest") || ProcessInfo.processInfo.environment["AIJIANPIAN_VERIFY_PICTURE"] == "1" {
            NSLog("Classroom 2x reconstruction produced a frame")
        }
    }()

    private final class Session {
        let processor = VTFrameProcessor()
        let sourcePool: CVPixelBufferPool
        let outputPool: CVPixelBufferPool

        init?(width: Int, height: Int) {
            guard VTLowLatencySuperResolutionScalerConfiguration.isSupported,
                  VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: width, frameHeight: height).contains(2) else { return nil }
            let config = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: width, frameHeight: height, scaleFactor: 2)
            func pool(_ attributes: [String: Any]) -> CVPixelBufferPool? {
                var pool: CVPixelBufferPool?
                guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess else { return nil }
                return pool
            }
            guard let source = pool(config.sourcePixelBufferAttributes), let output = pool(config.destinationPixelBufferAttributes) else { return nil }
            do { try processor.startSession(configuration: config) } catch { return nil }
            sourcePool = source
            outputPool = output
        }

        func buffer(from pool: CVPixelBufferPool) -> CVPixelBuffer? {
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            return buffer
        }
    }

    // One in-flight request also bounds retained source frames when VideoToolbox stalls.
    private let available = DispatchSemaphore(value: 1)
    private let worker = DispatchQueue(label: "Editroom.classroom.superResolution", qos: .userInitiated)
    // Only access these while holding the semaphore. Session creation and disposal run on the worker.
    private var lastSize: CGSize = .zero
    private var session: Session?

    private final class FrameResult: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var image: CIImage?

        func finish(_ image: CIImage?) {
            self.image = image
            done.signal()
        }
    }

    /// A nil result makes the compositor scale the current source frame normally.
    func doubled(_ image: CIImage, context: CIContext, time: Double) -> CIImage? {
        let extent = image.extent
        guard extent.width >= 96, extent.height >= 96, extent.width <= 1280, extent.height <= 1280 else { return nil }
        let width = Int(ceil(extent.width / 2)) * 2
        let height = Int(ceil(extent.height / 2)) * 2
        let size = CGSize(width: width, height: height)
        guard available.wait(timeout: .now()) == .success else { return nil }

        if lastSize != size {
            worker.async { [self] in
                // End on our worker, never from a VideoToolbox completion callback.
                session?.processor.endSession()
                session = Session(width: width, height: height)
                lastSize = size
                available.signal()
            }
            return nil
        }
        guard let session else {
            available.signal()
            return nil
        }

        let result = FrameResult()
        worker.async { [self] in
            render(image, context: context, time: time, size: size, session: session) { enhanced in
                result.finish(enhanced)
                self.available.signal()
            }
        }
        // The processor may also stall after startup. Never hold a video frame past this budget.
        guard result.done.wait(timeout: .now() + .milliseconds(32)) == .success else { return nil }
        if result.image != nil { _ = Self.confirmed }
        return result.image
    }

    private func render(_ image: CIImage, context: CIContext, time: Double, size: CGSize,
                        session: Session, completion: @escaping (CIImage?) -> Void) {
        guard let src = session.buffer(from: session.sourcePool),
              let dst = session.buffer(from: session.outputPool) else { completion(nil); return }
        let stamp = CMTime(seconds: time, preferredTimescale: 60000)
        guard let input = VTFrameProcessorFrame(buffer: src, presentationTimeStamp: stamp),
              let output = VTFrameProcessorFrame(buffer: dst, presentationTimeStamp: stamp) else { completion(nil); return }
        context.render(image.clampedToExtent(), to: src, bounds: CGRect(origin: .zero, size: size), colorSpace: nil)
        let parameters = VTLowLatencySuperResolutionScalerParameters(sourceFrame: input, destinationFrame: output)
        let crop = CGRect(x: 0, y: 0, width: image.extent.width * 2, height: image.extent.height * 2)
        session.processor.process(parameters: parameters) { _, error in
            withExtendedLifetime((session, parameters)) {
                let enhanced = error == nil ? CIImage(cvPixelBuffer: dst, options: [.colorSpace: NSNull()]).cropped(to: crop) : nil
                completion(enhanced)
            }
        }
    }
}
