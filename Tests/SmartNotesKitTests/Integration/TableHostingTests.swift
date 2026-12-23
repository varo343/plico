import AppKit
import SwiftUI
import Testing
@testable import SmartNotesKit

/// The table in a real window: what a click can reach.
@MainActor
@Suite(.serialized) struct TableHostingTests {
    private func cells(_ window: NSWindow) -> [TableCellNSTextView] {
        func collect(_ view: NSView) -> [TableCellNSTextView] {
            (view as? TableCellNSTextView).map { [$0] } ?? view.subviews.flatMap(collect)
        }
        return collect(window.contentView!).sorted {
            let a = $0.convert($0.bounds, to: nil), b = $1.convert($1.bounds, to: nil)
            return a.maxY != b.maxY ? a.maxY > b.maxY : a.minX < b.minX
        }
    }

    /// A short cell in a row made tall by its neighbour: its text view covers
    /// the whole cell, margins included, so a click anywhere in it lands.
    @Test func everyCellIsClickableEdgeToEdge() async throws {
        let h = try await EditorHarness.make(blocks: [(.paragraph, .empty)])
        h.window.makeKeyAndOrderFront(nil)
        let long = String(repeating: "a long line that wraps ", count: 12)
        let table = NoteTable(rows: [[RichText(plain: "ID"), RichText(plain: "Prompt")],
                                     [RichText(plain: "OFF-01"), RichText(plain: long)]])
        h.editor.insertTable(table, relativeTo: h.editor.note.blocks[0].id)
        try await Task.sleep(for: .milliseconds(400))
        await h.pump()
        let views = cells(h.window)
        try #require(views.count == 4)
        let short = views[2].convert(views[2].bounds, to: nil)
        let tall = views[3].convert(views[3].bounds, to: nil)
        #expect(tall.height > 60)
        #expect(abs(short.height - tall.height) < 1)
        // The text sits inside the margins.
        #expect(views[2].textContainerInset == TableCellView.inset)
    }

    /// A wide table grows into the margin right of the text, and no further
    /// than the window; the text above keeps its width.
    @Test func wideTablesGrowIntoTheMargin() async throws {
        let h = try await EditorHarness.make(blocks: [(.paragraph, RichText(plain: "Text"))])
        h.window.makeKeyAndOrderFront(nil)
        let words = (0..<6).map { _ in RichText(plain: "averyveryverylongwordthatwillnotwrap") }
        h.editor.insertTable(NoteTable(rows: [words, words]), relativeTo: h.editor.note.blocks[0].id)
        try await Task.sleep(for: .milliseconds(400))
        await h.pump()
        let text = h.textViews[0].convert(h.textViews[0].bounds, to: nil)
        let right = cells(h.window).map { $0.convert($0.bounds, to: nil).maxX }.max() ?? 0
        // The text column is centred: it ends as far from the right edge as it starts from the left.
        let columnRight = h.window.contentView!.bounds.width - text.minX
        #expect(right > columnRight + 5)
        #expect(right <= h.window.contentView!.bounds.width)
    }
}
