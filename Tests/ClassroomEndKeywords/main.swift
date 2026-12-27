import AVFoundation
import CoreImage
import CryptoKit

typealias End = ClassroomEndKeywords
func hash(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

// Hash of the reviewed term list and the independently checked quarter-pixel layout.
var terms = "", positions = ""
var cells: [CGRect] = []
for (index, row) in End.rows.enumerated() {
    var left = row.x
    for text in row.text.split(separator: " ") {
        let width = CGFloat(text.count) * 10
        let cell = CGRect(x: left, y: row.y - 5, width: width, height: 10)
        cells.append(cell)
        terms += "\(text)\n"
        positions += "\(Int(cell.midX * 4))\t\(Int(row.y * 4))\t40\t\(index + 1)\t\(text)\n"
        left += width + 4.5
    }
}
precondition(cells.count == 331 && cells.filter { $0.minY < 504 }.count == 252)
precondition(hash(terms) == "9a13d324800db544fcafe57d5ef21bb4d47574e1512dd0a1df7b695fb3b78137")
precondition(hash(positions) == "333462a2a762251246dea2efb986ba32582683a5e1061c91da43f4657d113c11")
let compact = End.compactRows.flatMap { $0.text.split(separator: " ") }.joined(separator: "\n") + "\n"
precondition(compact == terms)
for row in End.compactRows {
    let words = row.text.split(separator: " ")
    let width = CGFloat(words.joined().count) * 5 + CGFloat(words.count - 1) * 2.25
    precondition(row.y <= 1582 || row.x + width <= 206.01 || row.x >= 873)
    precondition(row.y < 1756)
}
print("PASS 331 exact terms with original order, repetition and positions")

for step in [CMTime(value: 1,timescale: 30), CMTime(value: 1,timescale: 60),
             CMTime(value: 1001,timescale: 24000), CMTime(value: 1001,timescale: 30000)] {
    let cut = CMTimeMultiply(step, multiplier: 17)
    let tick = CMTime(value: 1, timescale: 120000)
    for end in [cut, cut - tick, cut + tick] {
        let mark = End(end: end, step: step, heading: nil)
        let timestamps = (0...20).map { CMTimeMultiply(step, multiplier: Int32($0)) }
        precondition(timestamps.filter(mark.includes) == [timestamps.last(where: { $0 < end })!])
        precondition(!mark.includes(end))
    }
    precondition(!End(end: step, step: step, heading: nil).includes(.zero))
}
precondition(!End.fits(CGSize(width: 1080, height: 1080)))
precondition(!End.fits(CGSize(width: 1080, height: 1350)))
precondition(!End.fits(CGSize(width: 1920, height: 1080)))
for y in [0, 58, 105, 205, 240] {
    let title = CGRect(x: 90, y: y, width: 900, height: 165)
    let mark = End(end: .zero, step: .zero, heading: title)
    precondition(!mark.headerArea.isEmpty && mark.headerArea.intersection(title).isEmpty)
}
print("PASS exact and fractional final frame, cover, crop exclusions and moved titles")
let low = End(end: .zero, step: .zero, heading: CGRect(x: 0, y: 1480, width: 1080, height: 400))
precondition(low.footerArea.minY > low.headerArea.maxY && low.footerArea.maxY < 504)
let giant = End(end: .zero, step: .zero, heading: CGRect(x: 0, y: 18, width: 1080, height: 476))
precondition(giant.headerArea.height == 0)
print("PASS oversized and legacy headings retain the approved terms")

let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
for w in [720,1080,2160] {
    let h = w * 16 / 9
    let frame = CGRect(x: 0, y: 0, width: w, height: h)
    precondition(End.fits(frame.size))
    let white = CIImage(color: .white).cropped(to: frame)
    let draw = End(end: .zero, step: .zero, heading: nil).applying(to: white)
    var bytes = [UInt8](repeating: 0, count: w*h*4)
    bytes.withUnsafeMutableBytes { data in
        context.render(draw, toBitmap: data.baseAddress!, rowBytes: w*4, bounds: frame, format: .RGBA8, colorSpace: nil)
    }
    let scale = CGFloat(w) / 1080
    for cell in cells {
        let rect = cell.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let visible = (Int(rect.minY)..<Int(rect.maxY)).contains { y in
            (Int(rect.minX)..<Int(rect.maxX)).contains { x in bytes[(y*w+x)*4] < 254 }
        }
        precondition(visible,"No text at \(cell) on \(w)")
    }
    let protected = [CGRect(x:0,y:235,width:1080,height:1271),
                     CGRect(x:218,y:1590,width:644,height:163),
                     CGRect(x:311,y:1755,width:455,height:165)]
    for box in protected {
        let r = box.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        for y in Int(r.minY)..<Int(r.maxY) {
            let start = (y*w + Int(r.minX))*4
            precondition(!bytes[start..<(start+Int(r.width)*4)].contains(where: { $0 != 255 }))
        }
    }
    let minValue = bytes.min()!
    precondition(minValue >= 240 && minValue < 252, "unexpected mask strength \(minValue)")
    print("PASS \(w)×\(h) all 331 text areas present, protected pixels unchanged, minimum \(minValue)")
}
