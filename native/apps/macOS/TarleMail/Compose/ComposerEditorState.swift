import Foundation
import Observation
import SwiftUI

/// The text of one composer and its formatting commands. The Format menu reaches it as the focused scene value, so
/// the menu and the toolbar of the window do the same.
@MainActor
@Observable
final class ComposerEditorState {
    var text = AttributedString()
    var selection = AttributedTextSelection()
    /// Set by the Format menu; the formatting bar opens its link editor and clears it.
    var linkRequest = false
    /// Set by the view; needed to tell whether a font is bold or italic.
    @ObservationIgnored var fontContext = EnvironmentValues().fontResolutionContext

    var html: String { RichText.html(from: text, context: fontContext) }
    var plain: String { RichText.plain(from: text) }

    func load(html: String) {
        text = RichText.attributed(fromHTML: html)
        selection = AttributedTextSelection()
    }

    // MARK: Inline formatting

    private var typing: AttributeContainer { selection.typingAttributes(in: text) }

    var isBold: Bool { typing.font?.resolve(in: fontContext).isBold == true }
    var isItalic: Bool { typing.font?.resolve(in: fontContext).isItalic == true }
    var isUnderlined: Bool { typing.underlineStyle != nil }
    var isStruckThrough: Bool { typing.strikethroughStyle != nil }
    var link: URL? { typing.link }

    func toggleBold() {
        let context = fontContext
        text.transformAttributes(in: &selection) { container in
            let font = container.font ?? .default
            container.font = font.bold(!font.resolve(in: context).isBold)
        }
    }

    func toggleItalic() {
        let context = fontContext
        text.transformAttributes(in: &selection) { container in
            let font = container.font ?? .default
            container.font = font.italic(!font.resolve(in: context).isItalic)
        }
    }

    func toggleUnderline() {
        text.transformAttributes(in: &selection) { $0.underlineStyle = $0.underlineStyle == nil ? .single : nil }
    }

    func toggleStrikethrough() {
        text.transformAttributes(in: &selection) { $0.strikethroughStyle = $0.strikethroughStyle == nil ? .single : nil }
    }

    func setLink(_ url: URL?) {
        text.transformAttributes(in: &selection) { $0.link = url }
    }

    // MARK: Lists and quotes

    enum Marker {
        case bullet, numbered, quote

        func prefix(number: Int) -> String {
            switch self {
            case .bullet: "• "
            case .numbered: "\(number). "
            case .quote: "> "
            }
        }

        func isPresent(in line: String) -> Bool {
            switch self {
            case .bullet: line.hasPrefix("• ")
            case .quote: line.hasPrefix(">")
            case .numbered: line.range(of: #"^\d+\. "#, options: .regularExpression) != nil
            }
        }

        func length(in line: String) -> Int {
            switch self {
            case .bullet: 2
            case .quote: line.hasPrefix("> ") ? 2 : 1
            case .numbered: line.range(of: #"^\d+\. "#, options: .regularExpression).map { line.distance(from: line.startIndex, to: $0.upperBound) } ?? 0
            }
        }
    }

    /// Adds the marker to the lines of the selection, or removes it when every one of them has it.
    func toggle(_ marker: Marker) {
        let characters = Array(text.characters)
        var starts = [0]
        for (offset, character) in characters.enumerated() where character == "\n" { starts.append(offset + 1) }
        func lineEnd(_ start: Int) -> Int { characters[start...].firstIndex(of: "\n") ?? characters.count }

        let range = selectedOffsets()
        let covered = starts.filter { $0 <= range.upperBound && lineEnd($0) >= range.lowerBound }
        guard !covered.isEmpty else { return }
        let lines = covered.map { String(characters[$0..<lineEnd($0)]) }
        let removing = lines.allSatisfy(marker.isPresent(in:))

        var shift = 0
        var last = (start: 0, end: 0)
        for (number, start) in covered.enumerated() {
            let line = lines[number]
            let index = text.index(text.startIndex, offsetByCharacters: start + shift)
            if removing {
                let length = marker.length(in: line)
                let end = text.index(index, offsetByCharacters: length)
                text.characters.removeSubrange(index..<end)
                shift -= length
            } else if !marker.isPresent(in: line) {
                let prefix = marker.prefix(number: number + 1)
                text.characters.insert(contentsOf: prefix, at: index)
                shift += prefix.count
            }
            last = (start + shift, start + shift + line.count)
        }
        let end = text.index(text.startIndex, offsetByCharacters: min(last.end, text.characters.count))
        selection = AttributedTextSelection(insertionPoint: end)
    }

    private func selectedOffsets() -> ClosedRange<Int> {
        func offset(_ index: AttributedString.Index) -> Int { text.characters.distance(from: text.startIndex, to: index) }
        switch selection.indices(in: text) {
        case .insertionPoint(let index):
            return offset(index)...offset(index)
        case .ranges(let ranges):
            guard let first = ranges.ranges.first, let last = ranges.ranges.last else { return 0...0 }
            return offset(first.lowerBound)...offset(last.upperBound)
        }
    }
}
