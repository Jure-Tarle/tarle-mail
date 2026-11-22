import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Pure helpers behind `AvatarView`, kept free of UI types so they are testable and deterministic.
public enum TMAvatar {
    /// One or two uppercase letters: first letters of the first and last word of `name`; the first
    /// letter of the address when there is no usable name. "?" when nothing usable remains.
    public static func initials(name: String?, email: String) -> String {
        let nameLetters = (name ?? "")
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { $0.first(where: \.isLetter) }
        if let first = nameLetters.first, let last = nameLetters.last {
            return nameLetters.count == 1 ? String(first).uppercased() : (String(first) + String(last)).uppercased()
        }
        if let letter = email.first(where: \.isLetter) {
            return String(letter).uppercased()
        }
        return "?"
    }

    /// Stable hue in 0..<1 from the address. FNV-1a over the lowercased UTF-8 bytes, because
    /// `hashValue` is randomised per process.
    public static func hue(email: String) -> Double {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return Double(hash % 360) / 360
    }

    /// Fill color for a hue. Saturation and brightness are chosen so white initials keep at least
    /// 4.5:1 contrast on every hue (asserted in the tests).
    public static func fill(hue: Double) -> TMRGB {
        let saturation = 0.65
        let brightness = 0.45
        let h = (hue - hue.rounded(.down)) * 6
        let sector = Int(h)
        let f = h - Double(sector)
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * f)
        let t = brightness * (1 - saturation * (1 - f))
        let (r, g, b): (Double, Double, Double) = switch sector {
        case 0: (brightness, t, p)
        case 1: (q, brightness, p)
        case 2: (p, brightness, t)
        case 3: (p, q, brightness)
        case 4: (t, p, brightness)
        default: (brightness, p, q)
        }
        func byte(_ value: Double) -> UInt8 { UInt8((value * 255).rounded()) }
        return TMRGB(red: byte(r), green: byte(g), blue: byte(b))
    }
}

/// Round avatar: the picture when `imageData` decodes, otherwise initials on a color derived from
/// the address.
public struct AvatarView: View {
    private let name: String?
    private let email: String
    private let imageData: Data?
    @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 40

    /// - Parameter size: diameter in points at the default text size; scales with Dynamic Type.
    public init(name: String?, email: String, imageData: Data? = nil, size: CGFloat = 40) {
        self.name = name
        self.email = email
        self.imageData = imageData
        _diameter = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    public var body: some View {
        content
            .frame(width: diameter, height: diameter)
            .clipShape(Circle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Avatar of \(displayName)"))
            .accessibilityAddTraits(.isImage)
    }

    private var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? email : trimmed
    }

    @ViewBuilder
    private var content: some View {
        if let image = imageData.flatMap(Self.image(from:)) {
            image
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                Color(TMAvatar.fill(hue: TMAvatar.hue(email: email)))
                Text(verbatim: TMAvatar.initials(name: name, email: email))
                    .font(.system(size: diameter * 0.4, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
            }
        }
    }

    private static func image(from data: Data) -> Image? {
        #if canImport(UIKit)
        UIImage(data: data).map(Image.init(uiImage:))
        #else
        NSImage(data: data).map(Image.init(nsImage:))
        #endif
    }
}

#Preview("Avatars") {
    HStack(spacing: 12) {
        AvatarView(name: "Ada Lovelace", email: "ada@example.com")
        AvatarView(name: nil, email: "grace@example.com")
        AvatarView(name: "Linus", email: "linus@example.com", size: 56)
    }
    .padding()
}
