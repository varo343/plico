import AppKit
import Foundation
import Testing
@testable import SmartNotesKit

@Suite struct ClipboardHTMLTests {
    private func table() -> NoteTable {
        var table = NoteTable(rows: [
            [RichText(plain: "Name"), RichText(plain: "Shot")],
            [RichText(runs: [TextRun("bold", marks: [.bold]), TextRun(" <x> & co", link: URL(string: "https://example.com"))]), RichText(plain: "two")],
            [RichText(plain: "line\nbreak"), RichText.empty],
        ], hasHeaderRow: true)
        table.setAlignment(.trailing, column: 1)
        table.addImages([TestImages.image(width: 600, height: 400), TestImages.image(width: 600, height: 400)], row: 1, column: 1)
        table.addImages([TestImages.image(width: 600, height: 400)], row: 2, column: 1)
        return table
    }

    private func count(_ needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    @Test func aTableComesOutAsATableWithItsPictures() throws {
        let html = ClipboardHTML.table(table())
        #expect(html.hasPrefix("<table") && html.hasSuffix("</table>"))
        #expect(count("<th ", in: html) == 2 && count("<td ", in: html) == 4)
        #expect(html.contains("<thead>") && html.contains("<tbody>"))
        // Every picture travels inside the HTML, at the size Plico shows it.
        #expect(count("src=\"data:image/jpeg;base64,", in: html) == 3)
        #expect(count("width=\"160\" height=\"107\"", in: html) == 2)
        #expect(count("width=\"240\" height=\"160\"", in: html) == 1)
        #expect(html.contains("align=\"right\""))
        // Formatting kept, text escaped, soft breaks as <br>.
        #expect(html.contains("<b>bold</b><a href=\"https://example.com\"> &lt;x&gt; &amp; co</a>"))
        #expect(html.contains("line<br>break"))
        // Plico's own HTML reader gets the same grid back.
        let parsed = try #require(HTMLTables.table(from: "<meta charset=\"utf-8\">" + html))
        #expect(parsed.rows.map { $0.map(\.plainText) } == table().rows.map { $0.map(\.plainText) })
        #expect(parsed.alignments == [.leading, .trailing] && parsed.hasHeaderRow)
    }

    @Test func picturesAreSentAtTheSizeTheyAreShown() throws {
        let big = TestImages.image(width: 4000, height: 1000)
        let data = try #require(ClipboardHTML.jpeg(big, width: 480, quality: 0.8))
        #expect(NoteImage.pixelSize(of: data) == CGSize(width: 480, height: 120))
        // Never enlarged.
        let small = try #require(ClipboardHTML.jpeg(TestImages.image(width: 40, height: 30), width: 480, quality: 0.8))
        #expect(NoteImage.pixelSize(of: data) != nil && NoteImage.pixelSize(of: small) == CGSize(width: 40, height: 30))
        let text = RichText(runs: [TextRun("run", link: URL(string: "javascript:alert(1)"))])
        #expect(ClipboardHTML.inline(text) == "run")
    }

    /// Teams refuses long pastes: the copy shrinks its pictures to fit, and
    /// past that names the ones that don't fit instead of failing.
    @Test func theCopyStaysWithinTheBudget() throws {
        var table = NoteTable(rows: [[RichText(plain: "a"), RichText(plain: "b")]], hasHeaderRow: false)
        table.addImages((0..<6).map { _ in TestImages.noisy(width: 800, height: 600) }, row: 0, column: 1)
        let paragraphs = [PastedParagraph(type: .table, content: .empty, table: table)]
        let roomy = ClipboardHTML.render(paragraphs, budget: 10_000_000)
        #expect(roomy.omitted == 0 && roomy.html.components(separatedBy: "<img ").count == 7)
        let sharp = roomy.html.utf16.count
        // A budget the sharpest pictures exceed: smaller ones, all of them.
        let smaller = ClipboardHTML.render(paragraphs, budget: sharp - 1)
        #expect(smaller.omitted == 0 && smaller.html.utf16.count < sharp && smaller.html.components(separatedBy: "<img ").count == 7)
        // A budget too small for all: as many as fit, the rest named, still within it.
        let smallest = ClipboardHTML.Renderer(quality: ClipboardHTML.qualities.last!).html(paragraphs).utf16.count
        let tight = ClipboardHTML.render(paragraphs, budget: smallest / 2)
        #expect(tight.html.utf16.count <= smallest / 2)
        #expect(tight.omitted > 0 && tight.omitted < 6 && tight.html.components(separatedBy: "[Image]").count - 1 == tight.omitted)
        #expect(ClipboardHTML.characterBudget < 250_000)
    }

    @Test func blocksAroundATableKeepTheirShape() {
        let html = ClipboardHTML.html(of: [
            PastedParagraph(type: .heading1, content: RichText(plain: "Plan")),
            PastedParagraph(type: .bulletItem, content: RichText(plain: "a")),
            PastedParagraph(type: .bulletItem, content: RichText(plain: "nested"), indentLevel: 1),
            PastedParagraph(type: .bulletItem, content: RichText(plain: "b")),
            PastedParagraph(type: .checklistItem, content: RichText(plain: "done"), isChecked: true),
            PastedParagraph(type: .table, content: RichText(plain: "Caption"), table: table()),
        ])
        #expect(html.contains("<h2>Plan</h2><ul><li>a<ul><li>nested</li></ul></li><li>b</li><li>☑ done</li></ul><table"))
        #expect(html.hasSuffix("</table><p><i>Caption</i></p>"))
    }

    @MainActor @Test func copyingATableWritesHTMLAndPastesBackLosslessly() throws {
        let pasteboard = NSPasteboard(name: .init("plico.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let paragraph = PastedParagraph(type: .table, content: .empty, table: table())
        BlockClipboard.write([paragraph], to: pasteboard)
        let html = try #require(pasteboard.string(forType: .html))
        #expect(html.contains("<table") && html.contains("data:image/jpeg;base64,"))
        #expect(pasteboard.string(forType: .string)?.contains("| Name | Shot |") == true)
        // Back in Plico the copy is the table block itself, pictures included.
        let pasted = PasteConverter.paragraphs(from: pasteboard, plainOnly: false, template: TextRun(""))
        #expect(pasted == [paragraph])
        // "Copy as Markdown" leaves the HTML out, so other apps paste the source.
        BlockClipboard.write([paragraph], rich: false, to: pasteboard)
        #expect(pasteboard.string(forType: .html) == nil && pasteboard.string(forType: .string) != nil)
    }
}
