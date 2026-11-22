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
}

/// Semantic colors. System colors for backgrounds and labels; only the brand accent is custom.
public enum TMColor {
    /// Brand accent: `#0b57d0` light, `#8ab4f8` dark.
    public static let accent = Color(light: TMPalette.accentLight, dark: TMPalette.accentDark)
    /// Text and icons placed on a filled accent surface.
    public static let onAccent = Color(light: TMPalette.onAccentLight, dark: TMPalette.onAccentDark)

    public static let background = platformBackground
    public static let secondaryBackground = platformSecondaryBackground
    public static let primaryLabel = Color.primary
    public static let secondaryLabel = Color.secondary
    public static let separator = platformSeparator

    public static let warning = Color.orange
    public static let danger = Color.red

    #if canImport(UIKit)
    private static let platformBackground = Color(uiColor: .systemBackground)
    private static let platformSecondaryBackground = Color(uiColor: .secondarySystemBackground)
    private static let platformSeparator = Color(uiColor: .separator)
    #else
    private static let platformBackground = Color(nsColor: .windowBackgroundColor)
    private static let platformSecondaryBackground = Color(nsColor: .controlBackgroundColor)
    private static let platformSeparator = Color(nsColor: .separatorColor)
    #endif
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
