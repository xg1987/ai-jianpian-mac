import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import AVFoundation

struct FirstFrameCover: Codable, Equatable {
    var headlinePlan: HeadlinePlan?
    var headlineReview: String?
    // A title plate does not require a frozen still. If the decoder could not
    // sample a frame, let the compositor show the moving picture from frame 0.
    var usesLiveFirstFrame: Bool?
    var id = UUID()
    var sourceTime: Double?
    var excludesCaptions: Bool?
    var base: Data
    var title: String
    var template: CoverTemplate
    var picture: Data
    var thumbnail: Data
    var classroomPlate: Data?
    var titleStyle: CoverTitleStyle?
    var edgeFilled: Bool?
    var pictureMatchesPreview: Bool?

    /// Old covers stored the composited first frame separately from the editable image.
    mutating func upgradeClassroomEdges() {
        guard edgeFilled != true, classroomPlate != nil, let source = NSImage(data: base),
              let full = NSBitmapImageRep(data: picture), let small = NSBitmapImageRep(data: thumbnail) else { return }
        var cleaned = base
        if sourceTime != nil, let bitmap = source.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let bounds = CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height)
            let inset = max(1, ceil(bounds.width / 360))
            if let pixels = bitmap.cropping(to: bounds.insetBy(dx: inset, dy: inset)),
               let data = NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]) { cleaned = data }
        }
        guard let image = NSImage(data: cleaned) else { return }
        func artwork(_ bitmap: NSBitmapImageRep) -> Data? {
            CoverArtwork.jpeg(image, canvas: CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh),
                              title: title, template: template, style: titleStyle ?? CoverTitleStyle(), classroom: true)
        }
        guard let updated = artwork(full), let thumb = artwork(small) else { return }
        base = cleaned
        picture = updated
        thumbnail = thumb
        edgeFilled = true
    }
}

enum ClassroomLayout {
    // Reference is 360 × 640. Core Image and AppKit both measure from the bottom.
    static func window(_ size: CGSize) -> CGRect {
        let bottom = (size.height * 138 / 640).rounded()
        let top = (size.height * 472 / 640).rounded()
        return CGRect(x: 0, y: bottom, width: size.width, height: top - bottom)
    }

    static let blankPlate: CIImage? = {
        guard let pixels = paper?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return CIImage(cgImage: pixels)
    }()

    static let titleCenter = CGPoint(x: 0.5, y: 125.0 / 640)
    static let paper: NSImage? = {
        guard let url = Bundle.main.url(forResource: "ClassroomGold", withExtension: "png"),
              let reference = NSImage(contentsOf: url) else { return nil }
        let size = CGSize(width: 360, height: 640)
        reference.size = size
        return NSImage(size: size, flipped: false) { rect in
            reference.draw(in: rect)
            // Continue the unlettered paper across the sample headline; preserve the original footer.
            reference.draw(in: CGRect(x: 0, y: 470, width: 360, height: 82),
                           from: CGRect(x: 0, y: 553, width: 360, height: 82), operation: .copy, fraction: 1)
            return true
        }
    }()
}

enum CoverTemplate: String, Codable, CaseIterable {
    case plain = "无模板", lower = "课堂标题", center = "居中题签"
}

enum CoverPalette: String, Codable, CaseIterable {
    case blackWhite, leaf, cinnabar, indigo, amber

    static let choices: [Self] = [.blackWhite, .cinnabar, .indigo, .amber]

    var name: String {
        switch self {
        case .blackWhite: "黑字白边"
        case .leaf: "青草绿"
        case .cinnabar: "朱砂红"
        case .indigo: "青瓷蓝"
        case .amber: "墨金"
        }
    }

    var inks: (fill: UInt32, inner: UInt32, outer: UInt32?) {
        switch self {
        case .blackWhite: (0x000000, 0xFFFFFF, nil)
        case .leaf: (0x261A1A, 0xFCF9F8, 0x47BE3C)
        case .cinnabar: (0xFFF2D5, 0x853829, 0xE3AD82)
        case .indigo: (0x153C50, 0xDEF6F4, 0x478899)
        case .amber: (0xFFDA89, 0x33283B, 0xA77D46)
        }
    }

    var fill: RGBA { RGBA(Color(hex: inks.fill)) }
}

struct CoverTitleStyle: Codable, Equatable {
    var fontName = ""
    var size = 74.5
    var color = RGBA.white
    var shadow = true
    var palette: CoverPalette?
    // Fraction of the canvas, measured from its top left.
    var center: CGPoint?
    // Absent on saved covers whose title could be freely positioned.
    var fixedClassroomHeading: Bool?

    static let classroomDefault = CoverTitleStyle(size: 102.12, color: .black, shadow: false,
                                                 palette: .blackWhite, fixedClassroomHeading: true)
}

private struct CoverLettering {
    let text: NSAttributedString
    let rightLeaning: Bool
    let widthScale: CGFloat
    let box: CGRect  // top-left coordinates shared by hit testing and rendering

    private static func classroomLines(_ title: String, face: NSFont, maxWidth: CGFloat) -> (String, CGFloat) {
        let parts = title.split(whereSeparator: { $0.isNewline }).map(String.init)
        guard let first = parts.first else { return ("", 1) }
        func width(_ line: String) -> CGFloat { (line as NSString).size(withAttributes: [.font: face]).width }
        var lines = [first]
        if parts.count > 1 {
            lines.append(parts.dropFirst().joined(separator: " "))
        } else if width(first) > maxWidth, first.count > 1 {
            let letters = Array(first)
            let pivot = letters.count / 2
            let breaks = (1..<letters.count).filter { letters[$0 - 1].isWhitespace || letters[$0 - 1].isPunctuation }
            let split = breaks.filter { abs($0 - pivot) <= max(1, letters.count / 6) }
                .min { abs($0 - pivot) < abs($1 - pivot) } ?? pivot
            lines = [String(letters[..<split]), String(letters[split...])].map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let widest = lines.map(width).max() ?? 0
        let scale = min(1, maxWidth / max(1, widest))
        return (lines.joined(separator: "\n"), scale)
    }

    init(_ title: String, style: CoverTitleStyle, template: CoverTemplate, canvas: CGSize, classroom: Bool = false) {
        let unit = min(canvas.width, canvas.height)
        rightLeaning = style.fixedClassroomHeading == true
        var font = TextStyle()
        font.fontName = style.fontName
        font.bold = true
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = template == .lower && !(classroom && rightLeaning) ? .left : .center
        paragraph.lineBreakMode = .byWordWrapping
        var face = TextRenderer.font(font, size: unit * style.size / 1080)
        var displayTitle = title
        var fit: CGFloat = 1
        if classroom {
            if style.fontName.isEmpty { face = EditorTypeface.font(ofSize: face.pointSize, weight: .black) }
            (displayTitle, fit) = Self.classroomLines(title, face: face, maxWidth: canvas.width * 0.88 - 2)
            if !rightLeaning { face = NSFontManager.shared.convert(face, toSize: face.pointSize * fit) }
            paragraph.lineBreakMode = .byClipping
            paragraph.minimumLineHeight = face.pointSize * 1.03
            paragraph.maximumLineHeight = paragraph.minimumLineHeight
            if rightLeaning { paragraph.paragraphSpacing = 16 * face.pointSize / CoverTitleStyle.classroomDefault.size }
        }
        widthScale = classroom && rightLeaning ? fit : 1
        var attributes: [NSAttributedString.Key: Any] = [
            .font: face,
            .foregroundColor: style.color.nsColor, .paragraphStyle: paragraph
        ]
        if rightLeaning {
            attributes[.obliqueness] = 0.17
            attributes[.kern] = -face.pointSize * 0.038
        }
        if style.shadow {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = unit * 0.006
            shadow.shadowOffset = CGSize(width: 0, height: -unit * 0.002)
            shadow.shadowColor = NSColor.black
            attributes[.shadow] = shadow
        }
        text = NSAttributedString(string: displayTitle, attributes: attributes)
        let limit = CGSize(width: canvas.width * 0.88, height: canvas.height * 0.90)
        let measured = text.boundingRect(with: CGSize(width: limit.width / widthScale, height: limit.height), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let outlineMargin = style.palette == nil ? 0 : unit * style.size / 1080 * 0.19
        let w = min(limit.width, ceil(measured.width * widthScale) + 1), h = min(limit.height, ceil(measured.height) + 1)
        if classroom && rightLeaning {
            // Keep the last line at the approved edge of the gold band at every render size.
            let bottom = canvas.height * (486.0 / 1920.0)
            box = CGRect(x: (canvas.width - w) / 2, y: max(outlineMargin, bottom - h), width: w, height: h)
            return
        }
        let defaultX = template == .lower ? canvas.width * 0.06 + w / 2 : canvas.width / 2
        let x = style.center.map { $0.x * canvas.width } ?? defaultX
        let y = (style.center?.y ?? (template == .center ? 0.515 : 0.825)) * canvas.height
        box = CGRect(x: min(max(outlineMargin, x - w / 2), canvas.width - w - outlineMargin), y: min(max(outlineMargin, y - h / 2), canvas.height - h - outlineMargin), width: w, height: h)
    }
}

extension FirstFrameCover {
    /// Same top-left layout as the saved artwork. Leave room for outlines
    /// when an editor moves or enlarges the heading.
    @MainActor var classroomHeadingBounds: CGRect? {
        guard classroomPlate != nil, !title.isEmpty else { return nil }
        let style = titleStyle ?? .classroomDefault
        let layout = CoverLettering(title, style: style, template: template,
                                    canvas: CGSize(width: 1080, height: 1920), classroom: true)
        let margin = ceil(style.size * 0.19) + 2
        return layout.box.insetBy(dx: -margin, dy: -margin)
    }

    /// Retitle the saved frame in place, including the plate used after frame zero.
    @MainActor func replacingClassroomTitle(_ newTitle: String) -> FirstFrameCover? {
        guard classroomPlate != nil else { return nil }
        if title == newTitle { return self }
        guard let image = NSImage(data: base), let full = NSBitmapImageRep(data: picture),
              let small = NSBitmapImageRep(data: thumbnail) else { return nil }
        let style = titleStyle ?? .classroomDefault
        func render(_ target: NSBitmapImageRep, plate: Bool = false) -> Data? {
            CoverArtwork.jpeg(image, canvas: CGSize(width: target.pixelsWide, height: target.pixelsHigh),
                              title: newTitle, template: template, style: style, classroom: true, plateOnly: plate || usesLiveFirstFrame == true)
        }
        guard let picture = render(full), let thumbnail = render(small), let plate = render(full, plate: true) else { return nil }
        var updated = self
        updated.id = UUID()
        updated.title = newTitle
        updated.headlineReview = nil
        updated.headlinePlan = nil
        updated.titleStyle = style
        updated.picture = picture
        updated.thumbnail = thumbnail
        updated.classroomPlate = plate
        return updated
    }

    /// The smart editor samples the same composed frame and paper aperture as the cover designer.
    @MainActor static func classroom(for project: Project, title: String, at time: Double, model: EditorModel, style: CoverTitleStyle = .classroomDefault, template: CoverTemplate = .plain) async -> FirstFrameCover? {
        var clean = project
        clean.firstFrameCover = nil
        clean.savedCaptionTracks = nil
        clean.removeCaptionTrack()
        clean.classroomBackground = true
        let generator = model.frameGenerator(for: clean, maxDimension: 4096)
        // A cut can fall on an undecodable boundary. Stay inside the first clip.
        let first = clean.clips.filter { $0.kind == .video }.min { $0.start < $1.start }
        var times = [time]
        if let first {
            times += [first.start + min(0.15,first.duration / 3), first.start + first.duration / 2]
        }
        var frame: (Double,Data,NSImage)?
        for t in times {
            if Task.isCancelled { return nil }
            if let generator, let cg = try? await generator.image(at: CompositionBuilder.time(t)).image,
               let base = CoverArtwork.sample(cg,classroom:true), let image = NSImage(data:base) {
                frame = (t,base,image)
                break
            }
        }
        let live = frame == nil
        if live {
            guard !Task.isCancelled, first != nil,
                  let url = Bundle.main.url(forResource:"ClassroomGold",withExtension:"png"),
                  let paper = try? Data(contentsOf:url), let preview = NSImage(data:paper) else { return nil }
            // This reference provides the colour space only; the paper centre
            // must never replace the first video frame.
            frame = (time,paper,preview)
        }
        guard let (sampleTime,base,image) = frame else { return nil }
        let size = CGSize(width: project.width, height: project.height)
        let ratio = 96 / max(size.width, size.height)
        let thumb = CGSize(width: max(1,(size.width*ratio).rounded()), height: max(1,(size.height*ratio).rounded()))
        func render(_ canvas: CGSize, plate: Bool = false) -> Data? {
            CoverArtwork.jpeg(image, canvas: canvas, title: title, template: template, style: style, classroom: true, plateOnly: plate || live)
        }
        guard let picture = render(size), let small = render(thumb), let plate = render(size, plate: true) else { return nil }
        return FirstFrameCover(usesLiveFirstFrame: live ? true : nil, sourceTime: sampleTime, excludesCaptions: true, base: base, title: title, template: template,
                               picture: picture, thumbnail: small, classroomPlate: plate, titleStyle: style,
                               edgeFilled: true, pictureMatchesPreview: true)
    }
}

private enum CoverArtwork {
    static func sample(_ cg: CGImage, classroom: Bool) -> Data? {
        let size = CGSize(width: cg.width, height: cg.height)
        var region = CGRect(origin: .zero, size: size)
        if classroom {
            let window = ClassroomLayout.window(size)
            region = CGRect(x: window.minX, y: size.height - window.maxY, width: window.width, height: window.height)
        }
        guard let pixels = cg.cropping(to: region) else { return nil }
        return NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:])
    }

    static func jpeg(_ image: NSImage, canvas: CGSize, title: String = "", template: CoverTemplate = .plain, style: CoverTitleStyle = CoverTitleStyle(), classroom: Bool = false, plateOnly: Bool = false) -> Data? {
        let w = Int(canvas.width), h = Int(canvas.height)
        // Keep the sampled frame's transfer curve. AVFoundation's tagged HDTV images
        // and the generic Rec.709 drawing space do not encode midtones identically.
        let sourceSpace = image.cgImage(forProposedRect: nil, context: nil, hints: nil)?.colorSpace
        let rgb = sourceSpace?.model == .rgb ? sourceSpace : CGColorSpace(name: CGColorSpace.sRGB)
        guard w > 0, h > 0, image.size.width > 0, image.size.height > 0, let rgb,
              let drawing = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                    space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let context = NSGraphicsContext(cgContext: drawing, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let rect = CGRect(origin: .zero, size: canvas)
        NSColor.black.setFill()
        rect.fill()
        var area = rect
        if classroom {
            guard let paper = ClassroomLayout.paper else { NSGraphicsContext.restoreGraphicsState(); return nil }
            paper.draw(in: rect)
            area = ClassroomLayout.window(canvas)
        }
        if !plateOnly {
            let sx = area.width / image.size.width, sy = area.height / image.size.height
            let scale = max(sx, sy)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            context.imageInterpolation = .high
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: area).addClip()
            image.draw(in: CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height))
            NSGraphicsContext.restoreGraphicsState()
        }
        let layout = CoverLettering(title, style: style, template: template, canvas: canvas, classroom: classroom)
        let box = CGRect(x: layout.box.minX, y: canvas.height - layout.box.maxY, width: layout.box.width, height: layout.box.height)
        draw(layout, in: box, palette: style.palette, context: context)
        NSGraphicsContext.restoreGraphicsState()
        guard let result = drawing.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: result).representation(using: .jpeg, properties: [.compressionFactor: 0.94])
    }

    static let samples: [CoverPalette: NSImage] = Dictionary(uniqueKeysWithValues: CoverPalette.allCases.map { palette in
        let canvas = CGSize(width: 160, height: 46)
        let image = NSImage(size: canvas, flipped: false) { _ in
            guard let context = NSGraphicsContext.current else { return false }
            var style = CoverTitleStyle()
            style.fontName = ""
            style.color = palette.fill
            style.shadow = false
            style.fixedClassroomHeading = palette == .blackWhite
            style.size = 600
            style.center = CGPoint(x: 0.5, y: 0.5)
            let layout = CoverLettering(palette.name, style: style, template: .plain, canvas: canvas)
            let box = CGRect(x: layout.box.minX, y: canvas.height - layout.box.maxY, width: layout.box.width, height: layout.box.height)
            draw(layout, in: box, palette: palette, context: context)
            return true
        }
        return (palette, image)
    })

    private static func draw(_ layout: CoverLettering, in box: CGRect, palette: CoverPalette?, context: NSGraphicsContext) {
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        // Keep the approved point size, baseline and line spacing even when an exact
        // user-supplied title is too wide. Generated titles normally fit at full width.
        context.cgContext.saveGState()
        defer { context.cgContext.restoreGState() }
        context.cgContext.translateBy(x: box.minX, y: box.minY)
        context.cgContext.scaleBy(x: layout.widthScale, y: 1)
        let box = CGRect(x: 0, y: 0, width: box.width / layout.widthScale, height: box.height)
        if let palette, layout.text.length > 0 {
            let text = NSMutableAttributedString(attributedString: layout.text)
            let range = NSRange(location: 0, length: text.length)
            context.cgContext.setLineJoin(.round)
            let inks = palette.inks
            var outlines: [(UInt32, Int)] = []
            if let outer = inks.outer { outlines.append((outer, 34)) }
            outlines.append((inks.inner, palette == .blackWhite && !layout.rightLeaning ? 12 : 18))
            for (color, width) in outlines {
                text.addAttributes([.strokeColor: NSColor(hex: color), .strokeWidth: width], range: range)
                text.draw(with: box, options: options)
                text.removeAttribute(.shadow, range: range)
            }
            text.removeAttribute(.strokeWidth, range: range)
            text.removeAttribute(.strokeColor, range: range)
            text.draw(with: box, options: options)
        } else {
            layout.text.draw(with: box, options: options)
        }

    }
}

private struct CoverScrubber: NSViewRepresentable {
    let focus: () -> Void
    let scrub: (Int) -> Void

    final class Surface: NSView {
        var focus: () -> Void = {}
        var scrub: (Int) -> Void = { _ in }
        private var lastX: CGFloat = 0
        private var residual: CGFloat = 0

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            focus()
            lastX = event.locationInWindow.x
            residual = 0
        }
        override func mouseDragged(with event: NSEvent) {
            let x = event.locationInWindow.x
            advance(x - lastX)
            lastX = x
        }
        override func scrollWheel(with event: NSEvent) {
            guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { super.scrollWheel(with: event); return }
            if event.phase == .began { focus(); residual = 0 }
            guard event.momentumPhase.isEmpty else { return }
            advance(event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1 : 8))
        }
        private func advance(_ points: CGFloat) {
            residual += points
            let frames = Int(residual / 6)
            if frames != 0 { residual -= CGFloat(frames) * 6; scrub(frames) }
        }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.focus = focus; view.scrub = scrub }
}

@MainActor
private final class CoverPreviewPanel: NSPanel {
    private final class Preview: ObservableObject {
        @Published var image: NSImage
        init(_ image: NSImage) { self.image = image }
    }
    private struct Picture: View {
        @ObservedObject var preview: Preview
        let scrub: (Int) -> Void
        var body: some View {
            Image(nsImage: preview.image).resizable().scaledToFit()
                .overlay { CoverScrubber(focus: {}, scrub: scrub).accessibilityHidden(true) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("完整封面")
        }
    }
    private let preview: Preview
    private let step: (Int, Bool) -> Void
    func display(_ image: NSImage) { preview.image = image }

    override func keyDown(with event: NSEvent) {
        if [123, 124].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            step(event.keyCode == 124 ? 1 : -1, event.isARepeat)
        } else { super.keyDown(with: event) }
    }

    private let previousPresentation: NSApplication.PresentationOptions
    override var canBecomeKey: Bool { true }

    init(image: NSImage, parent: NSWindow, screen: NSScreen, step: @escaping (Int, Bool) -> Void) {
        preview = Preview(image)
        self.step = step
        previousPresentation = NSApp.presentationOptions
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        title = "封面全屏预览"
        isReleasedWhenClosed = false
        worksWhenModal = true
        backgroundColor = .black
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        contentView = NSHostingView(rootView: ZStack(alignment: .bottomTrailing) {
            Color.black
            Picture(preview: preview, scrub: { step($0, false) })
            Button { [weak self] in self?.close() } label: {
                Label("退出全屏", systemImage: "arrow.down.right.and.arrow.up.left")
            }
            .keyboardShortcut(.cancelAction).font(EditingLibrary.directoryFont)
            .padding(16)
        }.preferredColorScheme(.dark))
        parent.addChildWindow(self, ordered: .above)
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        setFrame(screen.frame, display: true)
        makeKeyAndOrderFront(nil)
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func close() {
        guard let owner = parent else { return }
        owner.removeChildWindow(self)
        NSApp.presentationOptions = previousPresentation
        super.close()
        owner.makeKeyAndOrderFront(nil)
    }
}

@MainActor
private final class CoverTitlePanel: NSPanel {
    private let original: String
    private let write: (String) -> Void
    private var accepted = false

    init(titleText: String, parent: NSWindow, write: @escaping (String) -> Void) {
        original = titleText
        self.write = write
        let width: CGFloat = 340, height: CGFloat = 185
        super.init(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "编辑封面标题"
        worksWhenModal = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = true
        contentView = NSHostingView(rootView: CoverTitleEditor(title: titleText, write: write,
            cancel: { [weak self] in self?.close() },
            done: { [weak self] value in
                self?.write(value)
                self?.accepted = true
                self?.close()
            }).frame(width: width, height: height).preferredColorScheme(.dark))
        parent.addChildWindow(self, ordered: .above)
        let visible = parent.screen?.visibleFrame ?? parent.frame
        let x = min(max(visible.minX, parent.frame.minX - width - 8), visible.maxX - width)
        let y = min(max(visible.minY, parent.frame.midY - frame.height / 2), visible.maxY - frame.height)
        setFrameOrigin(CGPoint(x: x, y: y))
        makeKeyAndOrderFront(nil)
    }

    override func cancelOperation(_ sender: Any?) { close() }
    override func close() {
        guard let owner = parent else { return }
        if !accepted { write(original) }
        owner.removeChildWindow(self)
        super.close()
        owner.makeKeyAndOrderFront(nil)
    }
}

private struct CoverTitleEditor: View {
    @FocusState private var typing: Bool
    @State private var draft: String
    let write: (String) -> Void
    let cancel: () -> Void
    let done: (String) -> Void

    init(title: String, write: @escaping (String) -> Void, cancel: @escaping () -> Void,
         done: @escaping (String) -> Void) {
        _draft = State(initialValue: title)
        self.write = write
        self.cancel = cancel
        self.done = done
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextEditor(text: $draft)
                .font(EditorTypeface.ui(size: 19))
                .focused($typing)
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 7))
                .accessibilityLabel("标题内容")
                .onChange(of: draft) { _, text in write(text) }
            HStack {
                Spacer()
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button("完成") { done(draft) }.keyboardShortcut(.return, modifiers: .command)
            }
        }
        .font(EditingLibrary.directoryFont).padding(16)
        .onAppear { typing = true }
    }
}

struct CoverDesigner: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var time: Double
    @FocusState private var previewFocused: Bool
    @State private var base: Data?
    @State private var title: String
    @State private var style: CoverTitleStyle
    @State private var classroom: Bool
    @State private var titlePanel: CoverTitlePanel?
    @State private var showStyleControls = false
    @State private var dragStart: CGPoint?
    @State private var previewBase: NSImage?
    private let savedTemplate: CoverTemplate?
    @State private var sourceTime: Double?
    @State private var frameRequest: Double?
    @State private var generator: AVAssetImageGenerator?
    @State private var samplingTask: Task<Void, Never>?
    @State private var generatorClassroom: Bool?
    @State private var working = false
    @State private var error = ""
    @State private var rendered: NSImage?
    @State private var fullScreenPanel: CoverPreviewPanel?

    init(model: EditorModel) {
        self.model = model
        let cover = model.project.firstFrameCover
        let usePaper = cover.map { $0.classroomPlate != nil } ?? model.project.classroomBackground ?? true
        _classroom = State(initialValue: usePaper)
        let t = cover?.sourceTime ?? 0
        _time = State(initialValue: t)
        _frameRequest = State(initialValue: cover == nil ? t : cover?.sourceTime)
        _base = State(initialValue: cover?.base)
        _title = State(initialValue: cover?.title ?? "")
        var initialStyle = cover?.titleStyle ?? CoverTitleStyle()
        if cover?.titleStyle == nil && (cover?.title.isEmpty ?? true) {
            initialStyle = usePaper ? .classroomDefault : CoverTitleStyle(color: .black, shadow: false,
                                                                        palette: .blackWhite, center: CGPoint(x: 0.5, y: 0.5))
        }
        _style = State(initialValue: initialStyle)
        savedTemplate = cover?.template
        _sourceTime = State(initialValue: cover?.sourceTime)
    }

    private var palettePicker: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
            ForEach(CoverPalette.choices, id: \.self) { palette in
                let chosen = style.palette == palette && style.color == palette.fill
                Button {
                    if classroom && palette == .blackWhite && style.fixedClassroomHeading != true {
                        style = .classroomDefault
                    }
                    style.fontName = ""
                    style.color = palette.fill
                    style.palette = palette
                    showStyleControls = true
                } label: {
                    Group {
                        if let sample = CoverArtwork.samples[palette] {
                            Image(nsImage: sample).resizable().scaledToFit()
                        }
                    }
                    .frame(maxWidth: .infinity).frame(height: 27)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(chosen ? Theme.accent : .clear))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(palette.name)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
    }

    private var lastFrameIndex: Int {
        max(0, Int(ceil(model.project.duration * model.project.fps - 0.000001)) - 1)
    }

    private func selectFrame(_ index: Int) {
        let selected = Double(min(lastFrameIndex, max(0, index))) / model.project.fps
        time = selected
        frameRequest = selected
    }

    private func stepFrame(_ delta: Int, repeating: Bool) {
        guard model.project.duration > 0, !(repeating && working) else { return }
        selectFrame(Int((time * model.project.fps).rounded()) + delta)
    }

    private func canvas(limit: CGFloat) -> CGSize {
        let w = CGFloat(model.project.width), h = CGFloat(model.project.height)
        let s = min(1, limit / max(w,h))
        return CGSize(width: max(1, (w*s).rounded()), height: max(1, (h*s).rounded()))
    }

    private var template: CoverTemplate {
        savedTemplate ?? .plain
    }

    private func compose(limit: CGFloat, plateOnly: Bool = false) -> Data? {
        guard let base, let image = NSImage(data: base) else { return nil }
        return CoverArtwork.jpeg(image, canvas: canvas(limit: limit), title: title, template: template, style: style, classroom: classroom, plateOnly: plateOnly)
    }

    private func reloadPreviewBase() {
        previewBase = base.flatMap { data -> NSImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 640] as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: .zero)
        }
        refreshPreview()
    }

    private func refreshPreview() {
        rendered = previewBase.flatMap { CoverArtwork.jpeg($0, canvas: canvas(limit: 640), title: title,
            template: template, style: style, classroom: classroom) }.flatMap(NSImage.init(data:))
        if let panel = fullScreenPanel, panel.isVisible, let screen = panel.screen,
           let data = compose(limit: min(4096, max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor)),
           let image = NSImage(data: data) { panel.display(image) }
    }

    private func titleHandle(in size: CGSize) -> some View {
        let reference = canvas(limit: 640)
        let box = CoverLettering(title, style: style, template: template, canvas: reference, classroom: classroom).box
        let sx = size.width / reference.width, sy = size.height / reference.height
        return Rectangle().fill(.clear)
            .frame(width: max(22, box.width * sx + 8), height: max(22, box.height * sy + 8))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let origin = dragStart ?? CGPoint(x: box.midX / reference.width, y: box.midY / reference.height)
                    dragStart = origin
                    let hx = box.width / reference.width / 2, hy = box.height / reference.height / 2
                    let bottom = classroom ? 171.0 / 640 : 1.0
                    style.center = CGPoint(x: min(1-hx, max(hx, origin.x + value.translation.width / size.width)),
                                           y: max(hy, min(bottom-hy, max(hy, origin.y + value.translation.height / size.height))))
                }
                .onEnded { _ in dragStart = nil })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("拖动封面标题")
            .help("拖动标题调整位置")
            .position(x: box.midX * sx, y: box.midY * sy)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("封面设计").font(EditorTypeface.ui(size: 15, weight: .bold))
            Divider()
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("全片金色课堂背景", isOn: $classroom)
                    Button {
                        if let titlePanel, titlePanel.isVisible { titlePanel.makeKeyAndOrderFront(nil); return }
                        guard let key = NSApp.keyWindow else { return }
                        let owner = key.attachedSheet ?? key
                        titlePanel = CoverTitlePanel(titleText: title, parent: owner) { title = $0 }
                    } label: {
                        HStack {
                            Text("封面标题")
                            Spacer()
                            Image(systemName: "pencil")
                        }
                        .padding(.horizontal, 9).frame(height: 30)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("封面标题")
                    Text("标题模板")
                    palettePicker
                    if showStyleControls {
                        Divider()
                        HStack(spacing: 8) {
                            Text("字体")
                            FontPicker(selection: style.fontName) { style.fontName = $0 }
                        }
                        HStack(spacing: 8) {
                            Text("字号")
                            Spacer()
                            Button { style.size = max(16, style.size.rounded() - 1) } label: {
                                Image(systemName: "minus").frame(width: 18, height: 20)
                            }.buttonStyle(.plain).accessibilityLabel("减小字号").disabled(style.size <= 16)
                            TextField("字号", value: Binding(get: { Int(style.size.rounded()) },
                                set: { style.size = Double(min(200, max(16, $0))) }), format: .number)
                                .multilineTextAlignment(.center).frame(width: 42).accessibilityLabel("标题字号")
                            Button { style.size = min(200, style.size.rounded() + 1) } label: {
                                Image(systemName: "plus").frame(width: 18, height: 20)
                            }.buttonStyle(.plain).accessibilityLabel("增大字号").disabled(style.size >= 200)
                        }
                        ColorPicker("文字颜色", selection: Binding(get: { style.color.color }, set: { style.color = RGBA($0) }), supportsOpacity: false)
                        Toggle("文字阴影", isOn: $style.shadow)
                    }
                    Spacer()
                }.frame(width: 170)
                VStack(spacing: 10) {
                    ZStack {
                        Color.black
                        if let rendered {
                            Image(nsImage: rendered).resizable().scaledToFit()
                                .overlay {
                                    CoverScrubber(focus: { previewFocused = true }, scrub: { stepFrame($0, repeating: false) })
                                        .accessibilityHidden(true)
                                }
                                .overlay {
                                    if !title.isEmpty && !(classroom && style.fixedClassroomHeading == true) {
                                        GeometryReader { geometry in titleHandle(in: geometry.size) }
                                    }
                                }
                        }
                        if working { ProgressView() }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .focusable()
                    .focused($previewFocused)
                    .focusEffectDisabled()
                    .simultaneousGesture(TapGesture().onEnded { previewFocused = true })
                    .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { key in
                        guard model.project.duration > 0,
                              key.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
                        stepFrame(key.key == .rightArrow ? 1 : -1, repeating: key.phase == .repeat)
                        return .handled
                    }
                    .help("左右拖动画面或在触控板上横滑选帧，按 ← 或 → 微调一帧")
                    .overlay(alignment: .bottomTrailing) {
                        Button {
                            guard let owner = NSApp.keyWindow, let screen = owner.screen,
                                  let data = compose(limit: min(4096, max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor)),
                                  let picture = NSImage(data: data) else { return }
                            fullScreenPanel = CoverPreviewPanel(image: picture, parent: owner, screen: screen, step: stepFrame)
                        } label: {
                            Label("全屏预览", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        .padding(8).disabled(working || rendered == nil || !error.isEmpty)
                    }
                    HStack {
                        Button("添加本地封面") { loadImage() }
                        Text("视频选帧")
                        Slider(value: Binding(get: { time }, set: { t in
                            selectFrame(Int((t * model.project.fps).rounded()))
                        }), in: 0...Double(max(1, lastFrameIndex)) / model.project.fps)
                        .disabled(lastFrameIndex == 0)
                        .accessibilityLabel("选择视频帧")
                        Text(String(format: "%.2f 秒", sourceTime ?? time))
                    }
                    if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                }
            }
            Divider()
            HStack {
                if model.project.firstFrameCover != nil {
                    Button("移除封面") { model.mutate { $0.firstFrameCover = nil }; dismiss() }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("设为封面") { save() }.keyboardShortcut(.defaultAction).disabled(base == nil || working || !error.isEmpty)
            }
        }
        .font(EditingLibrary.directoryFont).padding(18).frame(width: 750, height: 490)
        .onAppear { reloadPreviewBase(); sampleSelection() }
        .onDisappear {
            samplingTask?.cancel()
            samplingTask = nil
            titlePanel?.close(); titlePanel = nil
            fullScreenPanel?.close(); fullScreenPanel = nil
        }
        .onChange(of: frameRequest) { _, _ in sampleSelection() }
        .onChange(of: classroom) { _, on in
            style.center = on ? ClassroomLayout.titleCenter : CGPoint(x: 0.5, y: 0.5)
            if sourceTime != nil || frameRequest != nil { frameRequest = time; sampleSelection() }
            refreshPreview()
        }
        .onChange(of: base) { _, _ in reloadPreviewBase() }
        .onChange(of: style) { _, _ in refreshPreview() }
        .onChange(of: title) { _, _ in refreshPreview() }
    }

    @MainActor
    private func sampleSelection() {
        guard frameRequest != nil, samplingTask == nil else { return }
        working = true
        error = ""
        samplingTask = Task { @MainActor in
            while let t = frameRequest, !Task.isCancelled {
                let usePaper = classroom
                if generator == nil || generatorClassroom != usePaper {
                    var original = model.project
                    original.firstFrameCover = nil
                    original.classroomBackground = usePaper
                    original.savedCaptionTracks = nil
                    original.removeCaptionTrack()
                    generator = model.frameGenerator(for: original, maxDimension: 4096)
                    generatorClassroom = usePaper
                }
                let sampled = try? await generator?.image(at: CompositionBuilder.time(t))
                guard !Task.isCancelled else { return }
                guard frameRequest != nil, classroom == usePaper else { continue }
                if let cg = sampled?.image {
                    if let data = CoverArtwork.sample(cg, classroom: usePaper) {
                        base = data
                        sourceTime = t
                    } else { error = "无法读取所选画面。" }
                } else { error = "这个位置的画面读取失败，可以重新选帧或添加本地图片。" }
                if frameRequest == t { break }
                error = ""
            }
            guard !Task.isCancelled else { return }
            working = false
            samplingTask = nil
        }
    }

    private func loadImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4096] as CFDictionary),
              let data = CoverArtwork.jpeg(NSImage(cgImage: cg, size: .zero), canvas: CGSize(width: cg.width, height: cg.height)) else {
            error = "无法读取这张图片，请重新选择。"; return
        }
        frameRequest = nil; sourceTime = nil; working = false; error = ""; base = data
    }

    private func save() {
        guard let base, let picture = compose(limit: 4096), let thumbnail = compose(limit: 96) else { return }
        let plate = classroom ? compose(limit: 4096, plateOnly: true) : nil
        guard !classroom || plate != nil else { return }
        let cover = FirstFrameCover(sourceTime: sourceTime, excludesCaptions: sourceTime != nil, base: base, title: title, template: template,
                                   picture: picture, thumbnail: thumbnail, classroomPlate: plate, titleStyle: style, edgeFilled: true, pictureMatchesPreview: true)
        model.mutate { $0.firstFrameCover = cover; $0.pendingHeadline = nil; $0.classroomBackground = classroom }
        model.seek(to: 0)
        dismiss()
    }
}
