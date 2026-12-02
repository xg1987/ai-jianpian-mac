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
            guard VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: width, frameHeight: height).contains(2) else { return nil }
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

        deinit { processor.endSession() }

        func buffer(from pool: CVPixelBufferPool) -> CVPixelBuffer? {
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            return buffer
        }
    }

    private let lock = NSLock()
    private var session: Session?
    private var lastSize: CGSize = .zero

    /// Input starts at (0,0). Pad to a size accepted by the scaler, then remove the padding.
    func doubled(_ image: CIImage, context: CIContext, time: Double) -> CIImage? {
        let extent = image.extent
        guard VTLowLatencySuperResolutionScalerConfiguration.isSupported,
              extent.width >= 96, extent.height >= 96, extent.width <= 1280, extent.height <= 1280 else { return nil }
        let width = Int(ceil(extent.width / 2)) * 2
        let height = Int(ceil(extent.height / 2)) * 2
        let size = CGSize(width: width, height: height)
        lock.lock()
        defer { lock.unlock() }
        if lastSize != size {
            session = Session(width: width, height: height)
            lastSize = size
        }
        guard let session, let src = session.buffer(from: session.sourcePool),
              let dst = session.buffer(from: session.outputPool) else { return nil }
        let stamp = CMTime(seconds: time, preferredTimescale: 60000)
        guard let input = VTFrameProcessorFrame(buffer: src, presentationTimeStamp: stamp),
              let output = VTFrameProcessorFrame(buffer: dst, presentationTimeStamp: stamp) else { return nil }
        context.render(image.clampedToExtent(), to: src, bounds: CGRect(origin: .zero, size: size), colorSpace: nil)
        let parameters = VTLowLatencySuperResolutionScalerParameters(sourceFrame: input, destinationFrame: output)
        // Called on a compositor worker. Wait for the output before handing it to Core Image.
        let done = DispatchSemaphore(value: 0)
        var succeeded = false
        session.processor.process(parameters: parameters) { _, error in
            succeeded = error == nil
            done.signal()
        }
        done.wait()
        guard succeeded else { return nil }
        _ = Self.confirmed
        return CIImage(cvPixelBuffer: dst, options: [.colorSpace: NSNull()]).cropped(to: CGRect(x: 0, y: 0, width: extent.width * 2, height: extent.height * 2))
    }
}
