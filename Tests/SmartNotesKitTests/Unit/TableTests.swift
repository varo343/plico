import Foundation
import Testing
@testable import SmartNotesKit

@Suite struct NoteTableTests {
    private func grid(_ rows: [[String]], header: Bool = true) -> NoteTable {
        NoteTable(rows: rows.map { $0.map { RichText(plain: $0) } }, hasHeaderRow: header)
    }

    private func texts(_ table: NoteTable) -> [[String]] {
        table.rows.map { $0.map(\.plainText) }
    }

    @Test func isAlwaysRectangularWithAtLeastOneCell() {
        let ragged = grid([["a", "b", "c"], ["d"]])
        #expect(texts(ragged) == [["a", "b", "c"], ["d", "", ""]])
        #expect(ragged.alignments == [.leading, .leading, .leading])
        let empty = NoteTable(rows: [])
        #expect(empty.rowCount == 1 && empty.columnCount == 1)
        #expect(NoteTable.empty().rowCount == 3 && NoteTable.empty().columnCount == 3)
    }

    @Test func rowsAndColumnsCanBeAddedMovedAndRemoved() {
        var table = grid([["H1", "H2"], ["a", "b"], ["c", "d"]])
        table.insertRow(at: 1)
        table.insertColumn(at: 2)
        #expect(texts(table) == [["H1", "H2", ""], ["", "", ""], ["a", "b", ""], ["c", "d", ""]])
        table.removeRow(at: 1)
        table.removeColumn(at: 2)
        #expect(texts(table) == [["H1", "H2"], ["a", "b"], ["c", "d"]])

        let moved = table.moveRow(2, by: -1)
        #expect(moved)
        #expect(texts(table) == [["H1", "H2"], ["c", "d"], ["a", "b"]])
        // The header row stays first.
        let aboveHeader = table.moveRow(1, by: -1)
        let headerDown = table.moveRow(0, by: 1)
        #expect(!aboveHeader && !headerDown)
        table.setAlignment(.trailing, column: 1)
        let movedColumn = table.moveColumn(1, by: -1)
        #expect(movedColumn)
        #expect(texts(table)[0] == ["H2", "H1"] && table.alignments == [.trailing, .leading])

        // The last row and column stay (deleting them deletes the table instead).
        var single = grid([["x"]])
        single.removeRow(at: 0)
        single.removeColumn(at: 0)
        #expect(texts(single) == [["x"]])
    }

    @Test func sortsBodyRowsByNumberOrTextWithEmptyCellsLast() {
        var table = grid([["Item", "Qty"], ["pear", "10"], ["", "2"], ["Apple", "9"], ["éclair", ""]])
        table.sortRows(byColumn: 1)
        #expect(texts(table).map { $0[1] } == ["Qty", "2", "9", "10", ""])
        table.sortRows(byColumn: 1, ascending: false)
        #expect(texts(table).map { $0[1] } == ["Qty", "10", "9", "2", ""])
        table.sortRows(byColumn: 0)
        #expect(texts(table).map { $0[0] } == ["Item", "Apple", "éclair", "pear", ""])

        var noHeader = grid([["b"], ["a"]], header: false)
        noHeader.sortRows(byColumn: 0)
        #expect(texts(noHeader) == [["a"], ["b"]])
    }

    @Test func cellPicturesFollowTheirCells() throws {
        var table = grid([["H", "Qty"], ["b", "2"], ["a", "1"]])
        let first = TestImages.image(), second = TestImages.image()
        table.addImages([first], row: 1, column: 1)
        table.addImages([second], row: 1, column: 1)
        table.sortRows(byColumn: 1)
        #expect(table.images(row: 2, column: 1) == [first, second] && table.images(row: 1, column: 1).isEmpty)
        table.insertColumn(at: 0)
        table.insertRow(at: 1)
        #expect(table.images(row: 3, column: 2) == [first, second])
        _ = table.moveColumn(2, by: -1)
        _ = table.moveRow(3, by: -1)
        #expect(table.images(row: 2, column: 1) == [first, second])
        #expect(table.images.count == table.rowCount && table.images.allSatisfy { $0.count == table.columnCount })
        #expect(try NoteTable.decode(from: table.encodedData()) == table)
        #expect(NoteExport.markdown(table: table).contains("*[Image]* *[Image]* 2"))
        table.removeImage(first.id, row: 2, column: 1)
        #expect(table.images(row: 2, column: 1) == [second])
        table.removeColumn(at: 1)
        #expect(!table.hasImages)
        // A picture alone keeps a table from counting as blank.
        var blank = NoteTable.empty()
        blank.addImages([first], row: 0, column: 0)
        #expect(!blank.isBlank)
        blank.removeImages(row: 0, column: 0)
        #expect(blank.isBlank)
        // At most `maxImagesPerCell` in a cell.
        blank.addImages(Array(repeating: first, count: NoteTable.maxImagesPerCell + 3), row: 0, column: 0)
        #expect(blank.images(row: 0, column: 0).count == NoteTable.maxImagesPerCell)
    }

    /// Tables saved by the build that allowed one picture per cell still open.
    @Test func readsTheOnePicturePerCellFormat() throws {
        let picture = TestImages.image()
        struct Old: Encodable {
            let version = 1
            let rows: [[RichText]]
            let images: [[NoteImage?]]
        }
        let data = try JSONEncoder().encode(Old(rows: [[RichText(plain: "a"), RichText(plain: "b")]], images: [[nil, picture]]))
        let table = try NoteTable.decode(from: data)
        #expect(table.images(row: 0, column: 1) == [picture] && table.images(row: 0, column: 0).isEmpty)
    }

    @Test func encodesLosslessly() throws {
        var table = grid([["**x**", "y"], ["1", "2"]], header: false)
        table[0, 0] = RichText(runs: [TextRun("bold", marks: [.bold]), TextRun(" link", link: URL(string: "https://example.com"))])
        table.setAlignment(.center, column: 1)
        let decoded = try NoteTable.decode(from: table.encodedData())
        #expect(decoded == table)
        #expect(throws: RichTextCodingError.unsupportedVersion(9)) {
            try NoteTable.decode(from: Data(#"{"version": 9, "rows": []}"#.utf8))
        }
    }
}

@Suite struct MarkdownTableTests {
    private let source = """
    Intro line
    | Name | Qty | Note |
    | :--- | --: | :---: |
    | **Tea** | 2 | `a\\|b` |
    | [Site](https://example.com) | 10 | one<br>two |
    After
    """

    @Test func pastedMarkdownTablesBecomeTableBlocks() throws {
        #expect(MarkdownImport.looksLikeMarkdown("| a | b |\n|---|---|\n| 1 | 2 |"))
        let paragraphs = MarkdownImport.paragraphs(source)
        #expect(paragraphs.map(\.type) == [.paragraph, .table, .paragraph])
        #expect(paragraphs[0].content.plainText == "Intro line" && paragraphs[2].content.plainText == "After")
        let table = try #require(paragraphs[1].table)
        #expect(table.hasHeaderRow && table.rowCount == 3 && table.columnCount == 3)
        #expect(table.alignments == [.leading, .trailing, .center])
        #expect(table[1, 0].runs == [TextRun("Tea", marks: [.bold])])
        #expect(table[1, 2].runs == [TextRun("a|b", marks: [.code])])
        #expect(table[2, 0].runs.first?.link == URL(string: "https://example.com"))
        #expect(table[2, 2].plainText == "one\ntwo")
    }

    @Test func notATableWithoutADelimiterRowOrInsideCode() {
        #expect(MarkdownImport.paragraphs("a | b\nc | d").allSatisfy { $0.type == .paragraph })
        #expect(MarkdownImport.paragraphs("| a | b |\n| --- |").allSatisfy { $0.table == nil }) // cell counts differ
        #expect(MarkdownImport.paragraphs("```\n| a | b |\n|---|---|\n```").allSatisfy { $0.table == nil })
        #expect(MarkdownImport.paragraphs("Title\n---").allSatisfy { $0.table == nil })
    }

    @Test func rowsWithMoreOrFewerCellsAreEvenedOut() throws {
        let table = try #require(MarkdownImport.paragraphs("| a | b |\n|---|---|\n| 1 |\n| 1 | 2 | 3 |")[0].table)
        #expect(table.rows.map { $0.map(\.plainText) } == [["a", "b"], ["1", ""], ["1", "2"]])
    }

    @Test func writtenAsMarkdownAndReadBack() throws {
        let table = try #require(MarkdownImport.paragraphs(source)[1].table)
        let markdown = NoteExport.markdown(table: table)
        #expect(markdown.hasPrefix("| Name | Qty | Note |\n| --- | ---: | :---: |\n| **Tea** | 2 | `a\\|b` |"))
        #expect(markdown.contains("one<br>two"))
        #expect(MarkdownImport.paragraphs(markdown).first?.table == table)

        // Without a header row: an empty one, dropped again when read.
        var plain = table
        plain.hasHeaderRow = false
        let read = try #require(MarkdownImport.paragraphs(NoteExport.markdown(table: plain)).first?.table)
        #expect(read == plain)
    }

    @Test func noteExportWritesTablesAndCaptions() throws {
        let table = NoteTable(rows: [[RichText(plain: "A")], [RichText(plain: "1")]])
        let note = Note(title: "T", createdAt: .now, manualRank: "i", blocks: [
            NoteBlock(type: .table, rank: "a", content: RichText(plain: "Totals"), table: table),
        ])
        let markdown = NoteExport.markdown(note)
        #expect(markdown.contains("| A |\n| --- |\n| 1 |\n\n*Totals*"))
        let json = try NoteExport.json([note], exportedAt: .now)
        let document = try JSONDecoder.withISODates.decode(NoteExport.Document.self, from: json)
        #expect(document.notes[0].blocks[0].table == table)
    }

    @Test func copiedTablesReadAsMarkdownInOtherApps() {
        let table = NoteTable(rows: [[RichText(plain: "A"), RichText(plain: "B")], [RichText(plain: "1"), RichText(plain: "2")]])
        let text = BlockEditing.plainText(of: [PastedParagraph(type: .table, content: .empty, table: table)])
        #expect(text == "| A | B |\n| --- | --- |\n| 1 | 2 |")
    }
}

@Suite struct HTMLTableTests {
    @Test func renderedTablesBecomeTableBlocks() throws {
        let html = """
        <p>Before</p>
        <table><thead><tr><th>Name</th><th style="text-align: right">Qty</th></tr></thead>
        <tbody><tr><td><strong>Tea</strong> &amp; milk</td><td>2</td></tr>
        <tr><td><a href="https://example.com">Site</a><br>line 2</td><td><code>x</code></td></tr>
        <tr><td colspan="2">wide</td></tr></tbody></table>
        <p>After</p>
        """
        let paragraphs = try #require(HTMLTables.paragraphs(html) { other in
            other.contains("Before") ? [PastedParagraph(content: RichText(plain: "Before"))]
                : other.contains("After") ? [PastedParagraph(content: RichText(plain: "After"))] : []
        })
        #expect(paragraphs.map(\.type) == [.paragraph, .table, .paragraph])
        let table = try #require(paragraphs[1].table)
        #expect(table.hasHeaderRow && table.alignments == [.leading, .trailing])
        #expect(table.rows.map { $0.map(\.plainText) } == [["Name", "Qty"], ["Tea & milk", "2"], ["Site\nline 2", "x"], ["wide", ""]])
        #expect(table[1, 0].runs.first == TextRun("Tea", marks: [.bold]))
        #expect(table[2, 0].runs.first?.link == URL(string: "https://example.com"))
        #expect(table[2, 1].runs == [TextRun("x", marks: [.code])])
        #expect(HTMLTables.paragraphs("<p>no table</p>") { _ in [] } == nil)
    }

    @Test func spreadsheetTablesHaveNoHeaderAndUnsafeLinksLoseTheirLink() throws {
        let table = try #require(HTMLTables.table(from: #"<table><tr><td>1</td><td><a href="javascript:alert(1)">x</a></td></tr></table>"#))
        #expect(!table.hasHeaderRow)
        #expect(table[0, 1].runs == [TextRun("x")])
    }
}

@Suite struct TableBlockRuleTests {
    private let table = NoteTable(rows: [[RichText(plain: "A")]])

    private func note(_ blocks: [NoteBlock]) -> Note {
        Note(createdAt: .now, manualRank: "i", blocks: blocks)
    }

    @Test func aPastedTableGoesInAsItsOwnBlock() throws {
        let line = NoteBlock(rank: "a")
        let paragraphs = [PastedParagraph(type: .table, content: .empty, table: table), PastedParagraph(content: RichText(plain: "after"))]
        let result = try #require(try BlockEditing.paste(note([line]), blockID: line.id, range: 0..<0, paragraphs: paragraphs))
        #expect(result.note.blocks.map(\.type) == [.table, .paragraph]) // the empty line made way
        #expect(result.note.blocks[0].table == table)

        // A table pasteboard entry without its grid is only its caption.
        let block = BlockEditing.block(from: PastedParagraph(type: .table, content: RichText(plain: "x")))
        #expect(block.type == .paragraph && block.table == nil)
    }

    @Test func backspaceNeverEatsATable() throws {
        let tableBlock = NoteBlock(type: .table, rank: "a", table: table)
        let after = NoteBlock(rank: "b")
        let base = note([tableBlock, after])
        #expect(try BlockEditing.mergeWithPrevious(base, blockID: tableBlock.id) == nil)
        // An empty line after it goes; the caret lands in the caption.
        let result = try #require(try BlockEditing.mergeWithPrevious(base, blockID: after.id))
        #expect(result.note.blocks.map(\.id) == [tableBlock.id] && result.focusBlockID == tableBlock.id)
    }

    @Test func tablesKeepTheirKindAndTakeNoNestingOrPictures() {
        let tableBlock = NoteBlock(type: .table, rank: "a", table: table)
        let row = NoteBlock(rank: "b", content: RichText(plain: "row"), detail: RichText(plain: "nested"))
        let base = note([tableBlock, row])
        #expect(BlockEditing.setType(base, blockID: tableBlock.id, to: .paragraph) == nil)
        #expect(BlockEditing.setType(base, blockID: row.id, to: .table) == nil)
        #expect(BlockEditing.nest(base, blockID: row.id, into: tableBlock.id) == nil)
        #expect(BlockEditing.nest(base, blockID: tableBlock.id, into: row.id) == nil)
        #expect(!BlockEditing.canAttachImage(base, to: tableBlock.id))
        #expect(BlockEditing.moveNestedRow(base, blockID: row.id, row: 0..<6, into: tableBlock.id) == nil)
    }

    @Test func duplicatesAndCopiesKeepTheGrid() throws {
        let tableBlock = NoteBlock(type: .table, rank: "a", content: RichText(plain: "cap"), table: table)
        let base = note([tableBlock])
        let duplicated = try #require(BlockEditing.duplicate(base, blockID: tableBlock.id))
        #expect(duplicated.note.blocks.map(\.table) == [table, table])
        #expect(BlockEditing.paragraphs(of: base, blockIDs: [tableBlock.id]).first?.table == table)
        #expect(base.duplicated(now: .now, manualRank: "j").blocks[0].table == table)
    }

    @Test func cellTextIsSearchable() {
        let tableBlock = NoteBlock(type: .table, rank: "a", table: NoteTable(rows: [[RichText(plain: "Fatturato")]]))
        #expect(NoteText.searchText(title: "", blocks: [tableBlock]).contains("fatturato"))
    }
}

private extension JSONDecoder {
    static var withISODates: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
