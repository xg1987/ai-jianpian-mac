import CoreImage

/// The moving classroom footage and the picture area of its cover share this grade.
enum ClassroomPicture {
    private static let dimension = 48

    private static let toneCube: Data = {
        var samples: [Float] = []
        samples.reserveCapacity(dimension * dimension * dimension * 4)
        let divisor = Float(dimension - 1)
        for blue in 0..<dimension {
            for green in 0..<dimension {
                for red in 0..<dimension {
                    let r = Float(red) / divisor
                    let g = Float(green) / divisor
                    let b = Float(blue) / divisor
                    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    // A single monotonic curve across the whole shot keeps facial modelling
                    // continuous where warm front light meets cool side light.
                    let middle = 4 * y * (1 - y)
                    let tone = y + 0.115 * middle
                    let chroma = max(r, g, b) - min(r, g, b)
                    let balance = middle * (1 - chroma) * (1 - chroma)
                    let redDifference = (r - y) * (1 - 0.15 * balance)
                    let blueDifference = (b - y) * (1 - 0.38 * balance)
                    // Correct the blue/yellow cast without changing luminance.
                    let greenDifference = -(0.2126 * redDifference + 0.0722 * blueDifference) / 0.7152
                    for difference in [redDifference, greenDifference, blueDifference] {
                        samples.append(min(1, max(0, tone + difference)))
                    }
                    samples.append(1)
                }
            }
        }
        return samples.withUnsafeBytes { Data($0) }
    }()

    static func enhanced(_ image: CIImage) -> CIImage {
        let bounds = image.extent
        guard !bounds.isEmpty else { return image }
        let balanced = image.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": dimension, "inputCubeData": toneCube
        ])
        // A small detail pass preserves lip and eyelid edges without smoothing the skin.
        return balanced.clampedToExtent().applyingFilter("CISharpenLuminance", parameters: [
            "inputSharpness": 0.55, "inputRadius": max(0.8, min(1.6, bounds.height / 900))
        ]).cropped(to: bounds)
    }
}
