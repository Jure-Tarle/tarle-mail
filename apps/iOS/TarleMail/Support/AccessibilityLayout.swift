import SwiftUI

private struct TitleOnlyAtAccessibilitySize: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        if typeSize.isAccessibilitySize {
            content.labelStyle(.titleOnly)
        } else {
            content
        }
    }
}

extension View {
    /// Drops the icon of a `Label` at the accessibility text sizes: the scaled icon would take the room the title needs,
    /// and the title would break inside words.
    func titleOnlyAtAccessibilitySize() -> some View {
        modifier(TitleOnlyAtAccessibilitySize())
    }
}
