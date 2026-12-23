import Foundation
import SwiftData
import Testing
@testable import SmartNotesKit

@MainActor
@Suite struct TableEditorModelTests {
    private func makeEditor(_ blocks: [NoteBlock]) throws -> (NoteEditorModel, AppDependencies, TestClock) {
        let deps = try AppDependencies.inMemory()
        let clock = TestClock(Date(timeIntervalSince1970: 1_790_000_000))
        let note = Note(createdAt: clock.now, manualRank: "i", blocks: blocks)
        try deps.notes.save(note)
        let editor = NoteEditorModel(note: note, repository: deps.notes, autosaveDelay: .seconds(60), now: { clock.now })
        return (editor, deps, clock)
    }

    private func cells(_ editor: NoteEditorModel, _ id: UUID) -> [[String]] {
        editor.table(of: id)?.rows.map { $0.map(\.plainText) } ?? []
    }

    @Test func insertTableReplacesAnEmptyLineAndFocusesTheFirstCell() throws {
        let (editor, _, _) = try makeEditor([NoteBlock(rank: "a", content: RichText(plain: "Intro")), NoteBlock(rank: "b")])
        let empty = editor.note.blocks[1].id
        editor.updateSelection(blockID: empty, range: 0..<0)
        editor.insertTable()
        #expect(editor.note.blocks.map(\.type) == [.paragraph, .table])
        let id = editor.note.blocks[1].id
        #expect(editor.table(of: id)?.rowCount == 3 && editor.table(of: id)?.columnCount == 3)
        #expect(editor.activeTableCell == TableCellPosition(blockID: id, row: 0, column: 0))
        #expect(editor.tableFocusRequest?.cell == editor.activeTableCell)
        editor.undo()
        #expect(editor.note.blocks.map(\.type) == [.paragraph, .paragraph])
    }

    @Test func slashTableIsOneUndoStep() throws {
        let (editor, _, _) = try makeEditor([NoteBlock(rank: "a", content: RichText(plain: "/table"))])
        let id = editor.note.blocks[0].id
        editor.updateSelection(blockID: id, range: 6..<6)
        editor.updateSlashToken(SlashTrigger.Token(range: 0..<6, query: "table"), blockID: id, anchor: nil)
        editor.applySlashCommand()
        #expect(editor.note.blocks.map(\.type) == [.table])
        editor.undo()
        #expect(editor.note.blocks.map(\.content.plainText) == ["/table"])
    }

    @Test func typingInCellsUndoesPerCellAndPutsTheCaretBack() throws {
        let tableBlock = NoteBlock(type: .table, rank: "a", table: .empty(rows: 2, columns: 2))
        let (editor, _, clock) = try makeEditor([tableBlock])
        let a = TableCellPosition(blockID: tableBlock.id, row: 0, column: 0)
        let b = TableCellPosition(blockID: tableBlock.id, row: 1, column: 1)
        editor.updateTableCellSelection(a, range: 0..<0)
        editor.setTableCell(RichText(plain: "N"), at: a)
        clock.advance(0.2)
        editor.setTableCell(RichText(plain: "Na"), at: a)
        editor.updateTableCellSelection(b, range: 0..<0)
        editor.setTableCell(RichText(plain: "42"), at: b)
        #expect(cells(editor, tableBlock.id) == [["Na", ""], ["", "42"]])
        #expect(editor.hasUnsavedChanges)

        editor.undo()
        #expect(cells(editor, tableBlock.id) == [["Na", ""], ["", ""]])
        #expect(editor.tableFocusRequest?.cell == b)
        editor.undo()
        #expect(cells(editor, tableBlock.id) == [["", ""], ["", ""]]) // the whole run in one cell
        #expect(editor.tableFocusRequest?.cell == a)
        editor.redo()
        #expect(cells(editor, tableBlock.id) == [["Na", ""], ["", ""]])
    }

    @Test func keyboardMovesBetweenCellsAndTabAddsARow() throws {
        let before = NoteBlock(rank: "a", content: RichText(plain: "Above"))
        let tableBlock = NoteBlock(type: .table, rank: "b", table: .empty(rows: 2, columns: 2))
        let (editor, _, _) = try makeEditor([before, tableBlock])
        let id = tableBlock.id
        func at(_ row: Int, _ column: Int) -> TableCellPosition { TableCellPosition(blockID: id, row: row, column: column) }

        editor.moveFromTableCell(at(0, 1), .next)
        #expect(editor.activeTableCell == at(1, 0))
        editor.moveFromTableCell(at(1, 0), .previous)
        #expect(editor.activeTableCell == at(0, 1))
        editor.moveFromTableCell(at(1, 1), .next) // the last cell: a new row
        #expect(editor.table(of: id)?.rowCount == 3 && editor.activeTableCell == at(2, 0))
        editor.moveFromTableCell(at(2, 0), .down) // past the last row: the caption
        #expect(editor.focusRequest?.blockID == id)
        editor.moveFromTableCell(at(0, 0), .up) // past the first row: the block above
        #expect(editor.focusRequest?.blockID == before.id)

        // ↓ from the block above goes into the first cell; ↑ from the caption into the last row.
        editor.focusNext(after: before.id)
        #expect(editor.activeTableCell == at(0, 0))
        editor.focusTableFromCaption(id)
        #expect(editor.activeTableCell == at(2, 0))
    }

    @Test func toolsEditTheGridAsOneUndoStepEach() throws {
        let table = NoteTable(rows: [["Name", "Qty"], ["b", "2"], ["a", "10"]].map { $0.map { RichText(plain: $0) } })
        let tableBlock = NoteBlock(type: .table, rank: "a", table: table)
        let (editor, _, _) = try makeEditor([tableBlock])
        let id = tableBlock.id
        editor.updateTableCellSelection(TableCellPosition(blockID: id, row: 1, column: 1), range: 0..<0)

        editor.sortTable(ascending: false)
        #expect(cells(editor, id) == [["Name", "Qty"], ["a", "10"], ["b", "2"]])
        editor.insertTableColumn(right: true)
        #expect(editor.table(of: id)?.columnCount == 3 && editor.activeTableCell?.column == 2)
        editor.insertTableRow(below: false)
        #expect(cells(editor, id)[1] == ["", "", ""])
        editor.setTableAlignment(.center)
        editor.toggleTableHeaderRow()
        #expect(editor.table(of: id)?.hasHeaderRow == false)
        editor.deleteTableColumn()
        editor.deleteTableRow()
        #expect(cells(editor, id) == [["Name", "Qty"], ["a", "10"], ["b", "2"]])
        for _ in 0..<7 { editor.undo() }
        #expect(editor.table(of: id) == table)
    }

    @Test func picturesGoIntoACellAndComeOutInOneUndoStepEach() throws {
        let tableBlock = NoteBlock(type: .table, rank: "a", table: .empty(rows: 2, columns: 2))
        let (editor, deps, _) = try makeEditor([tableBlock])
        let cell = TableCellPosition(blockID: tableBlock.id, row: 1, column: 1)
        let a = TestImages.image(), b = TestImages.image(), c = TestImages.image()
        editor.addTableCellImages([a, b], at: cell)   // a drop of two
        editor.addTableCellImages([c], at: cell)      // then one more
        func pictures() -> [NoteImage] { editor.table(of: tableBlock.id)?.images(row: 1, column: 1) ?? [] }
        #expect(pictures() == [a, b, c])
        #expect(editor.activeTableCell == cell)
        editor.flush()
        #expect(try deps.notes.note(id: editor.note.id)?.blocks[0].table?.images(row: 1, column: 1).map(\.data) == [a, b, c].map(\.data))
        editor.removeTableCellImage(b.id, at: cell)
        #expect(pictures() == [a, c])
        editor.removeTableCellImages(at: cell)
        #expect(pictures().isEmpty)
        editor.undo(); #expect(pictures() == [a, c])
        editor.undo(); #expect(pictures() == [a, b, c])
        editor.undo(); #expect(pictures() == [a, b])
        editor.undo(); #expect(pictures().isEmpty)
    }

    @Test func deletingTheLastRowDeletesTheTable() throws {
        let tableBlock = NoteBlock(type: .table, rank: "a", table: NoteTable(rows: [[RichText(plain: "only")]]))
        let (editor, _, _) = try makeEditor([NoteBlock(rank: "0", content: RichText(plain: "Keep")), tableBlock])
        editor.deleteTableRow(at: TableCellPosition(blockID: tableBlock.id, row: 0, column: 0))
        #expect(editor.note.blocks.map(\.type) == [.paragraph])
        #expect(editor.activeTableCell == nil)
        editor.undo()
        #expect(editor.note.blocks.map(\.type) == [.paragraph, .table])
    }

    @Test func pastingATableIntoACellFillsAndGrowsTheGrid() throws {
        let tableBlock = NoteBlock(type: .table, rank: "a", table: .empty(rows: 2, columns: 2))
        let (editor, _, _) = try makeEditor([tableBlock])
        let pasted = MarkdownImport.paragraphs("| x | y | z |\n|---|---|---|\n| 1 | 2 | 3 |")
        editor.pasteIntoTableCell(pasted, at: TableCellPosition(blockID: tableBlock.id, row: 1, column: 1), range: 0..<0)
        #expect(cells(editor, tableBlock.id) == [["", "", "", ""], ["", "x", "y", "z"], ["", "1", "2", "3"]])

        // Plain lines go into the cell, one per line.
        let cell = TableCellPosition(blockID: tableBlock.id, row: 0, column: 0)
        editor.pasteIntoTableCell(MarkdownImport.paragraphs("**one**\ntwo"), at: cell, range: 0..<0)
        #expect(editor.table(of: tableBlock.id)?[0, 0].plainText == "one\ntwo")
        #expect(editor.table(of: tableBlock.id)?[0, 0].runs.first?.marks == [.bold])
    }

    @Test func aBlockSelectionLeavesTheCell() throws {
        let tableBlock = NoteBlock(type: .table, rank: "a", table: .empty())
        let after = NoteBlock(rank: "b")
        let (editor, _, _) = try makeEditor([tableBlock, after])
        editor.updateTableCellSelection(TableCellPosition(blockID: tableBlock.id, row: 0, column: 0), range: 0..<0)
        #expect(editor.activeBlockID == tableBlock.id)
        editor.updateSelection(blockID: after.id, range: 0..<0)
        #expect(editor.activeTableCell == nil && editor.activeBlockID == after.id)
    }
}

@MainActor
@Suite struct MarkdownDropTests {
    @Test func droppedMarkdownFilesGoInWhereTheyAreDroppedInOneUndoStep() throws {
        let deps = try AppDependencies.inMemory()
        let first = NoteBlock(rank: "a", content: RichText(plain: "First"))
        let last = NoteBlock(rank: "b", content: RichText(plain: "Last"))
        let note = Note(createdAt: .now, manualRank: "i", blocks: [first, last])
        try deps.notes.save(note)
        let editor = NoteEditorModel(note: note, repository: deps.notes, autosaveDelay: .seconds(60))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("dropped.md")
        try "## Notes\n\n- one\n- two".write(to: file, atomically: true, encoding: .utf8)
        let picture = folder.appendingPathComponent("p.png")
        try Data([0x89]).write(to: picture)

        #expect(!editor.insertMarkdownFiles([picture], relativeTo: first.id, placeAfter: true))
        #expect(editor.insertMarkdownFiles([file], relativeTo: first.id, placeAfter: true))
        #expect(editor.note.blocks.map(\.content.plainText) == ["First", "Notes", "one", "two", "Last"])
        #expect(editor.note.blocks[1].type == .heading2 && editor.focusRequest?.blockID == editor.note.blocks[3].id)
        editor.undo()
        #expect(editor.note.blocks.map(\.content.plainText) == ["First", "Last"])
    }
}

@MainActor
@Suite struct TablePersistenceTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func tablesRoundTripThroughTheStore() throws {
        let repo = try AppDependencies.inMemory().notes
        var table = NoteTable(rows: [[RichText(plain: "A"), RichText(runs: [TextRun("b", marks: [.italic])])]], hasHeaderRow: false)
        table.setAlignment(.trailing, column: 1)
        let note = Note(createdAt: now, manualRank: Rank.initial, blocks: [
            NoteBlock(type: .table, rank: "a", content: RichText(plain: "Caption"), table: table),
        ])
        try repo.save(note)
        var loaded = try #require(try repo.note(id: note.id))
        #expect(loaded == note)
        loaded.blocks[0].table?[0, 0] = RichText(plain: "Changed")
        try repo.updateContent(id: note.id, title: "", blocks: loaded.blocks, updatedAt: now)
        #expect(try repo.note(id: note.id)?.blocks[0].table?[0, 0].plainText == "Changed")
        #expect(try repo.search("changed", in: .active).map(\.id) == [note.id])
    }

    /// A store written by the previous version (schema V5) opens unchanged:
    /// no block is a table, and saved emails stay.
    @Test func migratesAVersion5Store() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("SmartNotes.store")
        let noteID = UUID(), blockID = UUID()

        do {
            let schema = Schema(versionedSchema: SmartNotesSchemaV5.self)
            let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
            let context = ModelContext(container)
            let record = SmartNotesSchemaV5.NoteRecord(
                id: noteID, title: "Old", createdAt: now, updatedAt: now, isPinned: false, deletedAt: nil,
                priorityRaw: "none", plannedDay: nil, dueDay: nil, manualRank: Rank.initial, sourceExternalItemId: nil,
                searchText: "old", previewText: "", displayTitle: "Old"
            )
            context.insert(record)
            let block = SmartNotesSchemaV5.BlockRecord(
                id: blockID, typeRaw: BlockType.paragraph.rawValue, rank: "a", contentData: try RichText(plain: "Text").encodedData(),
                isChecked: false, indentLevel: 0, imageWidth: 120
            )
            context.insert(block)
            block.note = record
            context.insert(SmartNotesSchemaV5.ExternalItemRecord(
                id: UUID(), dedupeKey: "outlook|3:abc|m1", providerRaw: "outlook", accountId: "abc", externalId: "m1",
                internetMessageId: nil, subject: "Hello", senderName: nil, senderAddress: nil, preview: "", receivedAt: now,
                webUrlString: nil, isDismissedLocally: false, isSeenLocally: false, importRule: "mentions", lastSyncedAt: now
            ))
            try context.save()
        }

        let container = try PersistenceController.makeContainer(.onDisk(url))
        let repo = SwiftDataNoteRepository(container: container)
        var note = try #require(try repo.note(id: noteID))
        #expect(note.blocks.map(\.content.plainText) == ["Text"] && note.blocks[0].table == nil)
        note.blocks.append(NoteBlock(type: .table, rank: "b", table: .empty()))
        try repo.save(note)
        #expect(try repo.note(id: noteID)?.blocks.last?.table == .empty())
        let items = try SwiftDataExternalItemRepository(container: container).items(provider: .outlook, accountId: "abc", includeDismissed: true)
        #expect(items.map(\.subject) == ["Hello"] && items[0].workItem == nil)
    }
}

@MainActor
@Suite struct MarkdownFileImportTests {
    @Test func markdownFilesBecomeNotesAndOpen() throws {
        let deps = try AppDependencies.inMemory()
        let notes = NotesModel(repository: deps.notes, settings: deps.settings)
        notes.load()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("plan.md")
        let second = folder.appendingPathComponent("Prices.markdown")
        try "# Plan\n\nShip it".write(to: first, atomically: true, encoding: .utf8)
        try "| Item | € |\n|---|---|\n| Tea | 2 |".write(to: second, atomically: true, encoding: .utf8)
        let image = folder.appendingPathComponent("photo.png")
        try Data([0x89]).write(to: image)

        #expect(notes.importMarkdownFiles([first, second, image]) == 2)
        #expect(notes.activeNotes.map(\.displayTitle).sorted() == ["Plan", "Prices"])
        #expect(notes.editor?.note.title == "Prices")
        #expect(notes.editor?.note.blocks.first?.table?.rowCount == 2)

        #expect(notes.importMarkdownFiles([image]) == 0)
        #expect(notes.errorMessage != nil)
    }
}
