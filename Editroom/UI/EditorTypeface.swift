import SwiftUI

/// The Songti family used by the original AI剪片 editor, shared with the caption compositor.
enum EditorTypeface {
    static func font(ofSize size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let face: String
        switch weight {
        case .heavy, .black: face = "STSongti-SC-Black"
        case .semibold, .bold: face = "STSongti-SC-Bold"
        case .ultraLight, .thin, .light: face = "STSongti-SC-Light"
        default: face = "STSongti-SC-Regular"
        }
        return NSFont(name: face, size: size) ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func ui(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let native: NSFont.Weight
        switch weight {
        case .bold, .semibold: native = .bold
        case .heavy, .black: native = .heavy
        case .ultraLight, .thin, .light: native = .light
        default: native = .regular
        }
        return Font(font(ofSize: size, weight: native))
    }
}
