import Foundation
import SwiftUI
import Testing
@testable import TMDesign

// MARK: Contrast

@Test func contrastMatchesWCAGReferenceValues() {
    let black = TMRGB(hex: 0x000000)
    let white = TMRGB(hex: 0xFFFFFF)
    #expect(abs(TMContrast.ratio(black, white) - 21) < 0.001)
    #expect(abs(TMContrast.ratio(white, white) - 1) < 0.001)
    #expect(TMContrast.ratio(black, white) == TMContrast.ratio(white, black))
    // #767676 on white is the well-known AA boundary (4.54:1).
    #expect(abs(TMContrast.ratio(TMRGB(hex: 0x767676), white) - 4.54) < 0.01)
}

@Test func accentOnWhiteMeetsAA() {
    #expect(TMContrast.ratio(TMPalette.accentLight, TMPalette.backgroundLight) >= TMContrast.minimumTextRatio)
    // Web page background `--background` light.
    #expect(TMContrast.ratio(TMPalette.accentLight, TMRGB(hex: 0xF6F8FC)) >= TMContrast.minimumTextRatio)
}

@Test func whiteOnAccentMeetsAA() {
    #expect(TMContrast.ratio(TMPalette.onAccentLight, TMPalette.accentLight) >= TMContrast.minimumTextRatio)
}

@Test func darkAccentOnDarkBackgroundMeetsAA() {
    #expect(TMContrast.ratio(TMPalette.accentDark, TMPalette.backgroundDark) >= TMContrast.minimumTextRatio)
    // Text on a filled dark-mode accent surface (`--primary-foreground`).
    #expect(TMContrast.ratio(TMPalette.onAccentDark, TMPalette.accentDark) >= TMContrast.minimumTextRatio)
}

// MARK: Avatar

@Test func initialsFromName() {
    #expect(TMAvatar.initials(name: "Ada Lovelace", email: "x@example.com") == "AL")
    #expect(TMAvatar.initials(name: "  ada  king  lovelace ", email: "x@example.com") == "AL")
    #expect(TMAvatar.initials(name: "linus", email: "x@example.com") == "L")
    #expect(TMAvatar.initials(name: "Émile Zola", email: "x@example.com") == "ÉZ")
}

@Test func initialsFallBackToEmailThenQuestionMark() {
    #expect(TMAvatar.initials(name: nil, email: "grace@example.com") == "G")
    #expect(TMAvatar.initials(name: "   ", email: "grace@example.com") == "G")
    #expect(TMAvatar.initials(name: nil, email: "123@456") == "?")
    #expect(TMAvatar.initials(name: nil, email: "") == "?")
}

@Test func hueIsDeterministicAndCaseInsensitive() {
    let hue = TMAvatar.hue(email: "ada@example.com")
    #expect(hue == TMAvatar.hue(email: "ada@example.com"))
    #expect(hue == TMAvatar.hue(email: " Ada@Example.COM "))
    #expect((0..<1).contains(hue))
    // Pinned (FNV-1a 64 mod 360 = 298): must stay stable across launches and releases, or avatars change color.
    #expect(hue == 298.0 / 360)
    #expect(Set(["a@x.de", "b@x.de", "c@x.de", "d@x.de", "e@x.de"].map(TMAvatar.hue(email:))).count > 1)
}

@Test func whiteInitialsReadOnEveryHue() {
    let white = TMRGB(hex: 0xFFFFFF)
    for degree in 0..<360 {
        let fill = TMAvatar.fill(hue: Double(degree) / 360)
        #expect(TMContrast.ratio(white, fill) >= TMContrast.minimumTextRatio, "hue \(degree)")
    }
}

// MARK: Views

#if canImport(AppKit)
import AppKit

/// Hosts the view so SwiftUI evaluates `body` with a real environment.
@MainActor private func renders(_ view: some View) -> Bool {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: 320, height: 240)
    host.layoutSubtreeIfNeeded()
    return host.fittingSize.width > 0
}

@MainActor @Test func stateViewsRender() {
    #expect(renders(LoadingStateView()))
    #expect(renders(EmptyStateView(title: "No messages", systemImage: "tray", message: "Nothing here", action: StateAction("Refresh") {})))
    #expect(renders(EmptyStateView(title: "No messages", systemImage: "tray")))
    #expect(renders(ErrorStateView(message: "Failed") {}))
    #expect(renders(ErrorStateView(message: "Failed")))
    #expect(renders(OfflineBanner()))
    #expect(renders(OfflineBanner(detail: "Saved copy")))
    #expect(renders(PermissionDeniedView(reason: "No right")))
}

@MainActor @Test func avatarRendersInitialsAndImage() throws {
    #expect(renders(AvatarView(name: "Ada Lovelace", email: "ada@example.com")))
    let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
        NSColor.red.setFill()
        rect.fill()
        return true
    }
    let tiff = try #require(image.tiffRepresentation)
    let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
    #expect(renders(AvatarView(name: nil, email: "a@x.de", imageData: png)))
    #expect(renders(AvatarView(name: nil, email: "a@x.de", imageData: Data([0, 1, 2]))))
}
#endif

@Test func secondaryLabelMeetsAAOnSystemBackgrounds() {
    // Light: white, grouped and macOS window backgrounds. Dark: black, grouped, elevated and macOS window.
    for background in [0xFFFFFF, 0xF2F2F7, 0xEEF3FB, 0xECECEC, 0xE5E5EA] as [UInt32] {
        #expect(TMContrast.ratio(TMPalette.secondaryLabelLight, TMRGB(hex: background)) >= TMContrast.minimumTextRatio)
    }
    for background in [0x000000, 0x1C1C1E, 0x202124, 0x2C2C2E, 0x323232, 0x3A3A3C] as [UInt32] {
        #expect(TMContrast.ratio(TMPalette.secondaryLabelDark, TMRGB(hex: background)) >= TMContrast.minimumTextRatio)
    }
}

@Test func secondaryStyleFollowsTheHighlightOfARow() {
    #expect(TMSecondaryStyle.followsHighlight(.increased))
    #expect(!TMSecondaryStyle.followsHighlight(.standard))
}

@Test func highlightedSecondaryTextMeetsAAOnTheAccentSelection() {
    // White at 85 % over the light accent (`TMSecondaryStyle` on a selected row), blended in sRGB: 0.85 * 255 + 0.15 * channel.
    let blended = TMRGB(hex: 0xDAE6F8)
    #expect(TMContrast.ratio(blended, TMPalette.accentLight) >= TMContrast.minimumTextRatio)
}
