import Foundation

/// An sRGB color with 8-bit channels. Plain value so contrast maths and tests need no UI framework.
public struct TMRGB: Sendable, Equatable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `0xRRGGBB`.
    public init(hex: UInt32) {
        self.init(
            red: UInt8((hex >> 16) & 0xFF),
            green: UInt8((hex >> 8) & 0xFF),
            blue: UInt8(hex & 0xFF)
        )
    }

    /// Components in 0...1 for platform color initialisers.
    public var unit: (red: Double, green: Double, blue: Double) {
        (Double(red) / 255, Double(green) / 255, Double(blue) / 255)
    }
}

/// WCAG 2.x contrast helpers.
public enum TMContrast {
    /// WCAG minimum for normal-size text (level AA).
    public static let minimumTextRatio = 4.5

    /// WCAG relative luminance, 0 (black) to 1 (white).
    public static func relativeLuminance(_ color: TMRGB) -> Double {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }

    /// Contrast ratio between two colors, 1...21, independent of argument order.
    public static func ratio(_ first: TMRGB, _ second: TMRGB) -> Double {
        let a = relativeLuminance(first)
        let b = relativeLuminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
