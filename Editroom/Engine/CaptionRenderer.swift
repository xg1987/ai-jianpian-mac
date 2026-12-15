import AppKit
import CoreImage

/// One caption as it's drawn: its words, which one is lit (the one being said), and when. Drawn in the
/// output's own frame, after any crop to another shape, so captions stay whole and in place on a
/// vertical or square export of a wide sequence.
struct CaptionLayer {
    let start: Double
    let end: Double
    let words: [String]
    let lit: Int?
    let style: CaptionStyle
    var singleLine = false

    /// The caption placed on a frame of this size.
    func image(output: CGSize) -> CIImage? {
        CaptionRenderer.image(words: words, lit: lit, style: style, output: output, singleLine: singleLine)
    }
}

enum CaptionRenderer {
    /// Each caption, split by word when the word being said lights up.
    static func layers(_ blocks: [CaptionBlock], style: CaptionStyle, output: CGSize) -> [CaptionLayer] {
        var out: [CaptionLayer] = []
        let layout = ChineseCaptionDisplay(style: style, output: output)
        for b in blocks {
            if b.words.contains(where: { $0.text.contains(where: ChineseCaptions.isHan) }) {
                out += layout.layers(for: b, style: style)
                continue
            }
            let words = b.words.map(\.text) + (b.translation.map { ["\n" + $0] } ?? [])
            guard style.highlight, words.count > 1 else {
                out.append(CaptionLayer(start: b.start, end: b.end, words: words, lit: style.highlight ? 0 : nil, style: style))
                continue
            }
            for (i, w) in b.words.enumerated() {
                let start = i == 0 ? b.start : w.start
                let end = i + 1 < b.words.count ? min(b.end, b.words[i + 1].start) : b.end
                guard end > start else { continue }
                out.append(CaptionLayer(start: start, end: end, words: words, lit: i, style: style))
            }
        }
        return out
    }

    private struct Key: Hashable {
        let words: [String]
        let lit: Int?
        /// The style, less its height in the frame (placed after drawing).
        let style: CaptionStyle
        let w: Int
        let h: Int
        let singleLine: Bool
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Key: CIImage] = [:]

    /// The caption, centred across the frame at the style's height. Drawn once and kept.
    static func image(words: [String], lit: Int?, style: CaptionStyle, output: CGSize, singleLine: Bool = false) -> CIImage? {
        guard !words.isEmpty, output.width > 0, output.height > 0 else { return nil }
        var look = style
        look.y = 0
        let key = Key(words: words, lit: lit, style: look, w: Int(output.width), h: Int(output.height), singleLine: singleLine)
        lock.lock()
        let hit = cache[key]
        lock.unlock()
        let drawn = hit ?? draw(words: words, lit: lit, style: style, output: output, singleLine: singleLine)
        guard let drawn else { return nil }
        if hit == nil {
            lock.lock()
            if cache.count > 400 { cache.removeAll() }
            cache[key] = drawn
            lock.unlock()
        }
        // Centred, its middle at the style's height, kept inside the frame.
        let scale = singleLine ? min(1, output.width * 0.9 / drawn.extent.width) : 1
        let fitted = drawn.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let e = fitted.extent
        let cy = (1 - style.y) * output.height
        let y = min(max(cy - e.height / 2, 0), output.height - e.height)
        return fitted.transformed(by: CGAffineTransform(translationX: ((output.width - e.width) / 2).rounded(), y: y.rounded()))
    }

    /// Caption words in the text colour, with an outline if it has one, the lit one in the highlight colour.
    private static func draw(words: [String], lit: Int?, style: CaptionStyle, output: CGSize, singleLine: Bool = false) -> CIImage? {
        let pt = CGFloat(style.size) * min(output.width, output.height) / 1080
        let ns = { (c: RGBA) in NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }
        let font = style.fontName.flatMap { NSFont(name: $0, size: pt) } ?? EditorTypeface.font(ofSize: pt)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = singleLine ? .byClipping : .byWordWrapping
        func text(fill: Bool) -> NSAttributedString {
            let s = NSMutableAttributedString()
            for (i, w) in words.enumerated() {
                // A little wider than a plain space: the outline eats into the gap.
                if i > 0 && ChineseCaptions.needsSpace(words[i-1], w) { s.append(NSAttributedString(string: " ", attributes: [.font: font, .kern: pt * 0.06])) }
                var attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para]
                if fill {
                    attrs[.foregroundColor] = ns(i == lit ? style.highlightColor : style.textColor)
                } else {
                    attrs[.foregroundColor] = ns(style.outlineColor)
                    attrs[.strokeColor] = ns(style.outlineColor)
                    attrs[.strokeWidth] = 22.0
                }
                s.append(NSAttributedString(string: w, attributes: attrs))
            }
            s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
            return s
        }
        let fill = text(fill: true), outline = text(fill: false)
        let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let bounds = fill.boundingRect(with: CGSize(width: singleLine ? .greatestFiniteMagnitude : output.width * 0.86, height: .greatestFiniteMagnitude), options: opts)
        let pad = ceil(pt * 0.3)
        let tw = ceil(bounds.width), th = ceil(bounds.height)
        let w = Int(tw + pad * 2), h = Int(th + pad * 2)
        guard w > 0, h > 0, w < 16384, h < 16384,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.setLineJoin(.round)
        let g = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = g
        let r = CGRect(x: pad, y: pad, width: tw, height: th)
        if style.outline { outline.draw(with: r, options: opts) }
        fill.draw(with: r, options: opts)
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }
}

/// Screen lines are derived from editable cues. The original recognition, text, and word times stay in the project.
private struct ChineseCaptionDisplay {
    typealias Word = CaptionBlock.Word
    let font: NSFont
    let limit: CGFloat

    init(style: CaptionStyle, output: CGSize) {
        // Measure at a fixed scale so a preview and its full-size export break at the same words.
        let size = CGFloat(style.size)
        font = style.fontName.flatMap { NSFont(name: $0, size: size) } ?? EditorTypeface.font(ofSize: size)
        limit = 1080 * output.width / max(1, min(output.width, output.height)) * 0.84
    }

    func layers(for block: CaptionBlock, style: CaptionStyle) -> [CaptionLayer] {
        var clauses: [[Word]] = []
        var clause: [Word] = []
        for (index, word) in block.words.enumerated() {
            let chars = Array(word.text)
            let times = word.hanTimes ?? []
            var hanIndex = 0
            var start = 0
            func appendPiece(upTo end: Int) {
                guard start < end else { return }
                var piece = word
                piece.text = String(chars[start..<end])
                if end == start + 1, ChineseCaptions.isHan(chars[start]), hanIndex < times.count {
                    piece.start = times[hanIndex].lowerBound
                    piece.end = times[hanIndex].upperBound
                    hanIndex += 1
                } else {
                    let unit = (word.end - word.start) / Double(chars.count)
                    piece.start = word.start + Double(start) * unit
                    piece.end = word.start + Double(end) * unit
                }
                clause.append(piece)
            }
            for i in chars.indices {
                let c = chars[i]
                let before = i > 0 ? chars[i-1] : (index > 0 ? block.words[index-1].text.last : nil)
                let after = i+1 < chars.count ? chars[i+1] : (index+1 < block.words.count ? block.words[index+1].text.first : nil)
                let numeric = (c == "." || c == ",") && before?.isNumber == true && after?.isNumber == true
                let stop = !numeric && ("，。！？、；：…,.!?;:".contains(c) || c.isNewline)
                let quote = "“”‘’「」『』《》".contains(c)
                if stop || quote || c.isWhitespace {
                    appendPiece(upTo: i)
                    if stop && !clause.isEmpty { clauses.append(clause); clause.removeAll(keepingCapacity: true) }
                    start = i + 1
                } else if i > start && (ChineseCaptions.isHan(c) || before.map(ChineseCaptions.isHan) == true) {
                    // A retyped Chinese phrase may have just one recognition timestamp.
                    appendPiece(upTo: i)
                    start = i
                }
            }
            appendPiece(upTo: chars.count)
        }
        if !clause.isEmpty { clauses.append(clause) }
        let lines = clauses.flatMap { paginate($0) }
        var result: [CaptionLayer] = []
        for (i, line) in lines.enumerated() {
            let first = max(block.start, i == 0 ? block.start : line[0].start)
            let last = min(block.end, i + 1 < lines.count ? lines[i+1][0].start : block.end)
            let words = line.map(\.text) + (block.translation.map { ["\n" + $0] } ?? [])
            func append(_ start: Double, _ end: Double, _ lit: Int?) {
                guard end > start else { return }
                result.append(CaptionLayer(start: start, end: end, words: words, lit: lit,
                                           style: style, singleLine: block.translation == nil))
            }
            var cursor = first
            if style.highlight {
                for (j, word) in line.enumerated() {
                    let start = max(cursor, min(last, word.start))
                    let end = max(start, min(last, word.end, j + 1 < line.count ? line[j+1].start : last))
                    append(cursor, start, nil)
                    append(start, end, j)
                    cursor = end
                }
            }
            append(cursor, last, nil)
        }
        return result
    }

    private func paginate(_ words: [Word]) -> [[Word]] {
        let boundaries = ChineseCaptions.boundaries(words)
        var result: [[Word]] = []
        var start = 0
        while start < words.count {
            var width: CGFloat = 0
            var end = start
            var naturalEnd = start
            var clauseEnd: Int?
            while end < words.count {
                let w = words[end].text
                let space = end > start && ChineseCaptions.needsSpace(words[end-1].text, w)
                let advance = ((space ? " " + w : w) as NSString).size(withAttributes: [.font: font]).width
                    + (space ? font.pointSize * 0.06 : 0)
                if end > start && width + advance > limit { break }
                width += advance
                if boundaries.contains(end) {
                    naturalEnd = end + 1
                    if width >= limit * 0.55 && naturalEnd < words.count {
                        let next = words[naturalEnd..<min(naturalEnd + 3, words.count)].map(\.text).joined()
                        if ["是", "因为", "但是", "所以", "而且", "如果", "虽然", "不过", "其实", "就是", "那么"].contains(where: next.hasPrefix) { clauseEnd = naturalEnd }
                    }
                }
                end += 1
            }
            if end < words.count && naturalEnd > start { end = clauseEnd ?? naturalEnd }
            result.append(Array(words[start..<end]))
            start = end
        }
        return result
    }
}
