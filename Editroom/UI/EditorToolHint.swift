import SwiftUI

extension View {
    func editorToolHint(_ label: String, trailing: Bool = false) -> some View {
        modifier(EditorToolHint(label: label, trailing: trailing))
    }
}

private struct EditorToolHint: ViewModifier {
    let label: String
    let trailing: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .overlay(alignment: trailing ? .bottomTrailing : .bottom) {
                if hovered {
                    Text(verbatim: label)
                        .font(EditorTypeface.ui(size: 13, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 5))
                        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.text.opacity(0.25)) }
                        .fixedSize()
                        .offset(y: 30)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .zIndex(hovered ? 1 : 0)
    }
}
