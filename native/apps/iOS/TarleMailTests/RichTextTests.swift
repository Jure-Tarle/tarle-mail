import SwiftUI
import Testing
@testable import TarleMail

/// The composer's rich text survives the trip to HTML and back: the marker and text colours of the keyboard bar and
/// bulleted or numbered lists, besides the inline styles.
@MainActor
@Suite("Rich text")
struct RichTextTests {
    private let context = EnvironmentValues().fontResolutionContext

    @Test func aHighlightBecomesAMarkedSpanAndComesBack() {
        var text = AttributedString("Bitte bis Freitag")
        let range = text.range(of: "Freitag")!
        text[range].backgroundColor = RichText.Marker.yellow.color
        let html = RichText.html(from: text, context: context)
        #expect(html == #"<div>Bitte bis <span style="background-color:#FFE66D">Freitag</span></div>"#)
        let back = RichText.attributed(fromHTML: html)
        #expect(back[back.range(of: "Freitag")!].backgroundColor == RichText.Marker.yellow.color)
        #expect(back[back.range(of: "Bitte")!].backgroundColor == nil)
    }

    @Test func aTextColourBecomesAColouredSpanAndComesBack() {
        var text = AttributedString("Wichtig")
        text.foregroundColor = RichText.Ink.red.color
        let html = RichText.html(from: text, context: context)
        #expect(html == #"<div><span style="color:#D70015">Wichtig</span></div>"#)
        #expect(RichText.attributed(fromHTML: html).runs.first?.foregroundColor == RichText.Ink.red.color)
    }

    @Test func markAndUnknownColoursFromOtherMailClients() {
        let marked = RichText.attributed(fromHTML: "<p>a <mark>b</mark> <span style=\"color: rgb(1,2,3)\">c</span></p>")
        #expect(marked[marked.range(of: "b")!].backgroundColor == RichText.Marker.yellow.color)
        #expect(marked[marked.range(of: "c")!].foregroundColor == nil)
        #expect(String(marked.characters) == "a b c")
    }

    @Test func listsBecomeHTMLListsAndComeBack() {
        let text = AttributedString("Einkauf:\n• Milch\n• Brot\n1. Erstens\n2. Zweitens")
        let html = RichText.html(from: text, context: context)
        #expect(html == "<div>Einkauf:</div><ul><li>Milch</li><li>Brot</li></ul><ol><li>Erstens</li><li>Zweitens</li></ol>")
        #expect(String(RichText.attributed(fromHTML: html).characters) == "Einkauf:\n• Milch\n• Brot\n1. Erstens\n2. Zweitens")
    }

    @Test func listLinesAreToggledForTheSelectedParagraphs() {
        let text = "Milch\nBrot\nKäse"
        #expect(RichText.togglingList(.bulleted, in: text, lines: 0...1) == "• Milch\n• Brot\nKäse")
        #expect(RichText.togglingList(.bulleted, in: "• Milch\n• Brot", lines: 0...1) == "Milch\nBrot")
        #expect(RichText.togglingList(.numbered, in: "• Milch\nBrot", lines: 0...1) == "1. Milch\n2. Brot")
    }
}
