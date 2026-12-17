import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Brand values from the web app (`src/app/globals.css`, `:root` and `.dark`). Reference for the
/// tokens below and for the `AccentColor` asset sets; contrast is asserted in the tests.
public enum TMPalette {
    public static let accentLight = TMRGB(hex: 0x0B57D0)
    public static let accentDark = TMRGB(hex: 0x8AB4F8)
    public static let onAccentLight = TMRGB(hex: 0xFFFFFF)
    public static let onAccentDark = TMRGB(hex: 0x202124)
    public static let backgroundLight = TMRGB(hex: 0xFFFFFF)
    public static let backgroundDark = TMRGB(hex: 0x202124)
    /// Secondary text, darker than the system grey so it meets WCAG AA (4.5:1) on every system
    /// background, grouped and elevated ones included. Google grey 700 light, grey 300 dark.
    public static let secondaryLabelLight = TMRGB(hex: 0x5F6368)
    public static let secondaryLabelDark = TMRGB(hex: 0xBDC1C6)
}

/// Semantic colors. System colors for backgrounds and the primary label; the accent and, on iOS, the secondary label are custom.
public enum TMColor {
    /// Brand accent: `#0b57d0` light, `#8ab4f8` dark.
    public static let accent = Color(light: TMPalette.accentLight, dark: TMPalette.accentDark)
    /// Text and icons placed on a filled accent surface.
    public static let onAccent = Color(light: TMPalette.onAccentLight, dark: TMPalette.onAccentDark)

    public static let background = platformBackground
    public static let secondaryBackground = platformSecondaryBackground
    public static let primaryLabel = Color.primary
    /// iOS: a darker grey than the system's, which only nearly passes AA on grouped backgrounds.
    /// macOS: the system secondary label, which adapts to selected (emphasized) table and list rows.
    public static let secondaryLabel = platformSecondaryLabel
    public static let separator = platformSeparator

    public static let warning = Color.orange
    public static let danger = Color.red

    #if canImport(UIKit)
    private static let platformBackground = Color(uiColor: .systemBackground)
    private static let platformSecondaryBackground = Color(uiColor: .secondarySystemBackground)
    private static let platformSeparator = Color(uiColor: .separator)
    private static let platformSecondaryLabel = Color(light: TMPalette.secondaryLabelLight, dark: TMPalette.secondaryLabelDark)
    #else
    private static let platformBackground = Color(nsColor: .windowBackgroundColor)
    private static let platformSecondaryBackground = Color(nsColor: .controlBackgroundColor)
    private static let platformSeparator = Color(nsColor: .separatorColor)
    private static let platformSecondaryLabel = Color.secondary
    #endif
}

/// The secondary text style for list rows that can be selected or highlighted. `TMColor.secondaryLabel` is a fixed grey
/// on iOS, which stays dark on the blue of a selected row; this style follows the row while it is highlighted
/// (`backgroundProminence` is `.increased`) and is `TMColor.secondaryLabel` otherwise. Highlighted, it is the system's
/// primary style (white on the blue selection) at 85 %: the system's own `.secondary` is about 3.3:1 on the accent
/// selection and fails the 4.5:1 of the accessibility audit, 85 % white is about 5:1.
/// Use `.foregroundStyle(.tmSecondary)` in rows of a `List` with a selection.
public struct TMSecondaryStyle: ShapeStyle {
    public init() {}

    public func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        #if canImport(UIKit)
        Self.followsHighlight(environment.backgroundProminence) ? AnyShapeStyle(.primary.opacity(0.85)) : AnyShapeStyle(TMColor.secondaryLabel)
        #else
        // The system secondary label already adapts to selected rows on macOS.
        AnyShapeStyle(.secondary)
        #endif
    }

    /// True while a row is highlighted (iOS; on macOS the system style does this by itself).
    static func followsHighlight(_ prominence: BackgroundProminence) -> Bool {
        prominence == .increased
    }
}

extension ShapeStyle where Self == TMSecondaryStyle {
    /// See ``TMSecondaryStyle``.
    public static var tmSecondary: TMSecondaryStyle { TMSecondaryStyle() }
}

extension Color {
    /// A color that resolves to `light` or `dark` with the current appearance on both platforms.
    public init(light: TMRGB, dark: TMRGB) {
        #if canImport(UIKit)
        self.init(uiColor: UIColor { traits in
            Self.platform(traits.userInterfaceStyle == .dark ? dark : light)
        })
        #else
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return Self.platform(isDark ? dark : light)
        })
        #endif
    }

    /// A fixed sRGB color.
    public init(_ rgb: TMRGB) {
        let c = rgb.unit
        self.init(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: 1)
    }

    #if canImport(UIKit)
    private static func platform(_ rgb: TMRGB) -> UIColor {
        let c = rgb.unit
        return UIColor(red: c.red, green: c.green, blue: c.blue, alpha: 1)
    }
    #else
    private static func platform(_ rgb: TMRGB) -> NSColor {
        let c = rgb.unit
        return NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
    }
    #endif
}
