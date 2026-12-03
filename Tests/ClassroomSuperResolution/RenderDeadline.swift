// Build together with Editroom/Engine/ClassroomSuperResolution.swift on macOS.
import CoreImage
import Foundation
import VideoToolbox

@main
enum RenderDeadline {
    static func main() {
        guard #available(macOS 26.0, *), VTLowLatencySuperResolutionScalerConfiguration.isSupported else {
            print("Skipped: system super resolution unavailable")
            return
        }

        let scaler = ClassroomSuperResolution.shared
        let context = CIContext()
        let base = CIImage(color: CIColor(red: 0.25, green: 0.50, blue: 0.75))
        let group = DispatchGroup()

        // A cold model (or a busy model at a different size) must never block the compositor.
        for width in [640, 480, 640, 480] {
            DispatchQueue.global().async(group: group) {
                let image = base.cropped(to: CGRect(x: 0, y: 0, width: width, height: 360))
                for frame in 0..<12 {
                    if let enhanced = scaler.doubled(image, context: context, time: Double(frame) / 30) {
                        precondition(enhanced.extent.size == CGSize(width: width * 2, height: 720))
                    }
                }
            }
        }
        guard group.wait(timeout: .now() + .seconds(2)) == .success else {
            print("A compositor request stalled behind the optional system scaler")
            exit(1)
        }
        print("All 48 frame requests returned within the deadline")
    }
}
