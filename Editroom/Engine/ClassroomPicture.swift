import CoreImage

struct ClassroomBeautySettings: Codable, Hashable {
    var denoise = 35.0
    var smoothing: Double?
    var brightening: Double?
    var evenness = 30.0
}

struct ClassroomPictureSettings: Codable, Hashable {
    var midtonePercent = 61.5
    var redCorrection = 0.15
    var blueCorrection = 0.38
    var beauty: ClassroomBeautySettings?
    var sharpness = 0.55
    var fixedRadius: Double?
    var superResolution = true
    var enlargementThreshold = 1.4

    static let standard = Self()
    static let automaticRadius = 0.8...1.6

    func radius(for height: CGFloat) -> Double {
        fixedRadius ?? min(Self.automaticRadius.upperBound, max(Self.automaticRadius.lowerBound, height / 900))
    }
}

/// The moving classroom footage and the picture area of its cover share this grade.
enum ClassroomPicture {
    private static let dimension = 48

    private static let standardCube = makeCube(.standard)
    private static let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 12
        return cache
    }()

    static func cube(for options: ClassroomPictureSettings) -> Data {
        let standard = ClassroomPictureSettings.standard
        if options.midtonePercent == standard.midtonePercent && options.redCorrection == standard.redCorrection &&
            options.blueCorrection == standard.blueCorrection { return standardCube }
        let key = "\(options.midtonePercent)/\(options.redCorrection)/\(options.blueCorrection)" as NSString
        if let data = cache.object(forKey: key) { return data as Data }
        let data = makeCube(options)
        cache.setObject(data as NSData, forKey: key)
        return data
    }

    private static func makeCube(_ options: ClassroomPictureSettings) -> Data {
        let lift = Float((options.midtonePercent - 50) / 100)
        let redCorrection = Float(options.redCorrection), blueCorrection = Float(options.blueCorrection)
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
                    let tone: Float
                    if abs(lift) <= 0.25 { tone = y + lift * middle }
                    else {
                        // Extend the boundary parabola monotonically while mapping middle gray to the requested value.
                        let base = lift < 0 ? y*y : 1 - (1-y)*(1-y)
                        let pivot: Float = lift < 0 ? 0.25 : 0.75
                        let target = min(1, max(0, 0.5 + lift))
                        tone = base <= pivot ? base * target / pivot : target + (base-pivot) * (1-target) / (1-pivot)
                    }
                    let chroma = max(r, g, b) - min(r, g, b)
                    let balance = middle * (1 - chroma) * (1 - chroma)
                    let redDifference = (r - y) * (1 - redCorrection * balance)
                    let blueDifference = (b - y) * (1 - blueCorrection * balance)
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
    }

    static func enhanced(_ image: CIImage, settings: ClassroomPictureSettings = .standard, cube: Data? = nil) -> CIImage {
        let bounds = image.extent
        guard !bounds.isEmpty else { return image }
        let balanced = image.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": dimension, "inputCubeData": cube ?? self.cube(for: settings)
        ])
        // A small detail pass preserves lip and eyelid edges without smoothing the skin.
        return balanced.clampedToExtent().applyingFilter("CISharpenLuminance", parameters: [
            "inputSharpness": settings.sharpness, "inputRadius": settings.radius(for: bounds.height)
        ]).cropped(to: bounds)
    }
}
