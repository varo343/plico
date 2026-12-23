import Foundation
import SwiftData
import Testing
@testable import SmartNotesKit

/// A note kept as a book: several pages, edited one at a time.
@MainActor
@Suite struct PagesTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func makeEditor(_ blocks: [NoteBlock]) throws -> (NoteEditorModel, AppDependencies, Note) {
        let deps = try AppDependencies.inMemory()
        let clock = TestClock(now)
        let note = Note(createdAt: clock.now, manualRank: "i", blocks: blocks)
        try deps.notes.save(note)
        let editor = NoteEditorModel(note: note, repository: deps.notes, autosaveDelay: .seconds(60), now: { clock.now })
        return (editor, deps, note)
    }

    private func texts(_ editor: NoteEditorModel) -> [String] {
        editor.note.blocks.map(\.content.plainText)
    }

    /// Every page of the saved note, as the text of its blocks.
    private func savedPages(_ deps: AppDependencies, _ id: UUID) throws -> [[String]] {
        try #require(try deps.notes.note(id: id)).pages.map { $0.map(\.content.plainText) }
    }

    private func block(_ text: String, rank: String, page: Int = 0) -> NoteBlock {
        NoteBlock(rank: rank, content: RichText(plain: text), page: page)
    }

    @Test func aNewPageIsEmptyAndSavedWithTheOthers() throws {
        let (editor, deps, note) = try makeEditor([block("Cover", rank: "a")])
        #expect(editor.pageCount == 1 && editor.currentPage == 0)

        editor.addPage()
        #expect(editor.pageCount == 2 && editor.currentPage == 1)
        #expect(texts(editor) == [""])
        editor.setContent(RichText(plain: "Chapter one"), ofBlock: editor.note.blocks[0].id)
        editor.flush()
        #expect(try savedPages(deps, note.id) == [["Cover"], ["Chapter one"]])

        // Opened again, the note starts on its first page.
        let reopened = NoteEditorModel(note: try #require(try deps.notes.note(id: note.id)), repository: deps.notes)
        #expect(reopened.pageCount == 2 && reopened.currentPage == 0 && texts(reopened) == ["Cover"])
        reopened.goToPage(1)
        #expect(texts(reopened) == ["Chapter one"])
    }

    @Test func eachPageKeepsItsOwnEdits() throws {
        let (editor, deps, note) = try makeEditor([block("One", rank: "a"), block("Two", rank: "a", page: 1)])
        editor.goToPage(1)
        editor.setContent(RichText(plain: "Two, edited"), ofBlock: editor.note.blocks[0].id)
        editor.goToPage(0)
        #expect(texts(editor) == ["One"])
        editor.setContent(RichText(plain: "One, edited"), ofBlock: editor.note.blocks[0].id)
        editor.flush()
        #expect(try savedPages(deps, note.id) == [["One, edited"], ["Two, edited"]])
        // Past the last page and before the first, nothing happens.
        editor.goToPage(5)
        #expect(editor.currentPage == 1)
        editor.goToPage(-1)
        #expect(editor.currentPage == 0)
    }

    @Test func deletingAPageRenumbersTheRestAndUndoBringsItBack() throws {
        let (editor, deps, note) = try makeEditor([block("A", rank: "a"), block("B", rank: "a", page: 1), block("C", rank: "a", page: 2)])
        editor.goToPage(1)
        editor.deletePage()
        #expect(editor.pageCount == 2 && editor.currentPage == 0 && texts(editor) == ["A"])
        editor.flush()
        #expect(try savedPages(deps, note.id) == [["A"], ["C"]])

        editor.undo()
        #expect(editor.pageCount == 3 && editor.currentPage == 1 && texts(editor) == ["B"])
        editor.flush()
        #expect(try savedPages(deps, note.id) == [["A"], ["B"], ["C"]])

        // The only page of a note stays.
        let (single, _, _) = try makeEditor([block("Only", rank: "a")])
        single.deletePage()
        #expect(single.pageCount == 1 && texts(single) == ["Only"])
    }

    @Test func aPageMovesAndStaysShown() throws {
        let (editor, deps, note) = try makeEditor([block("A", rank: "a"), block("B", rank: "a", page: 1), block("C", rank: "a", page: 2)])
        editor.movePage(by: 1)
        #expect(editor.currentPage == 1 && texts(editor) == ["A"])
        editor.flush()
        #expect(try savedPages(deps, note.id) == [["B"], ["A"], ["C"]])
        editor.movePage(by: 5) // nowhere to go
        #expect(editor.currentPage == 1)
        editor.undo()
        editor.flush()
        #expect(try savedPages(deps, note.id) == [["A"], ["B"], ["C"]])
    }

    @Test func rowsMoveToTheEndOfAnotherPage() throws {
        let (editor, deps, note) = try makeEditor([block("Keep", rank: "a"), block("Move", rank: "b"), block("There", rank: "a", page: 1)])
        let moving = editor.note.blocks[1].id
        editor.moveBlocks([moving], toPage: 1)
        #expect(texts(editor) == ["Keep"])
        editor.flush()
        #expect(try savedPages(deps, note.id) == [["Keep"], ["There", "Move"]])
        editor.undo()
        #expect(texts(editor) == ["Keep", "Move"])

        // Moving every row off a page leaves an empty line to write on.
        editor.moveBlocks(editor.note.blocks.map(\.id), toPage: 1)
        #expect(texts(editor) == [""])
    }

    @Test func slashPageAddsAPageInOneUndoStep() throws {
        let (editor, _, _) = try makeEditor([block("Intro /page", rank: "a")])
        let id = editor.note.blocks[0].id
        editor.updateSelection(blockID: id, range: 11..<11)
        editor.updateSlashToken(SlashTrigger.Token(range: 6..<11, query: "page"), blockID: id, anchor: nil)
        editor.applySlashCommand()
        #expect(editor.pageCount == 2 && editor.currentPage == 1 && texts(editor) == [""])
        editor.undo()
        #expect(editor.pageCount == 1 && editor.currentPage == 0 && texts(editor) == ["Intro /page"])
    }

    @Test func exportsKeepThePages() throws {
        let note = Note(title: "Book", createdAt: now, manualRank: "i",
                        blocks: [block("First", rank: "a"), block("Second", rank: "a", page: 1)])
        let markdown = NoteExport.markdown(note)
        #expect(markdown.contains("First\n\n---\n\nSecond"))
        let json = try JSONDecoder.iso8601.decode(NoteExport.Document.self, from: NoteExport.json([note], exportedAt: now))
        #expect(json.notes[0].blocks.map(\.page) == [nil, 1])
        // A duplicate is the same book.
        #expect(note.duplicated(now: now, manualRank: "j").pages.map { $0.map(\.content.plainText) } == [["First"], ["Second"]])
    }

    @Test func blocksAreOrderedPageByPage() {
        let note = Note(createdAt: now, manualRank: "i",
                        blocks: [block("2a", rank: "a", page: 1), block("1b", rank: "z"), block("1a", rank: "b")])
        #expect(note.blocks.map(\.content.plainText) == ["1a", "1b", "2a"])
        #expect(note.pageCount == 2)
        // A page whose rows are all in the right column has just that one column.
        var right = block("Right", rank: "a", page: 1)
        right.column = 1
        let columns = Note(createdAt: now, manualRank: "i", blocks: [block("Left", rank: "a"), right])
        #expect(columns.blocks.map(\.column) == [0, 0])
    }

    /// A store written by the previous version (schema V6) opens unchanged:
    /// every block is on the first page.
    @Test func migratesAVersion6Store() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("SmartNotes.store")
        let noteID = UUID()

        do {
            let schema = Schema(versionedSchema: SmartNotesSchemaV6.self)
            let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
            let context = ModelContext(container)
            let record = SmartNotesSchemaV6.NoteRecord(
                id: noteID, title: "Old", createdAt: now, updatedAt: now, isPinned: false, deletedAt: nil,
                priorityRaw: "none", plannedDay: nil, dueDay: nil, manualRank: Rank.initial, sourceExternalItemId: nil,
                searchText: "old", previewText: "", displayTitle: "Old"
            )
            context.insert(record)
            for (rank, text) in [("a", "One"), ("b", "Two")] {
                let block = SmartNotesSchemaV6.BlockRecord(
                    id: UUID(), typeRaw: BlockType.paragraph.rawValue, rank: rank, contentData: try RichText(plain: text).encodedData(),
                    isChecked: false, indentLevel: 0, columnIndex: rank == "b" ? 1 : nil
                )
                context.insert(block)
                block.note = record
            }
            try context.save()
        }

        let container = try PersistenceController.makeContainer(.onDisk(url))
        let repo = SwiftDataNoteRepository(container: container)
        var note = try #require(try repo.note(id: noteID))
        #expect(note.pageCount == 1 && note.blocks.map(\.page) == [0, 0] && note.blocks.map(\.column) == [0, 1])
        note.blocks.append(block("Next page", rank: "a", page: 1))
        try repo.save(note)
        #expect(try repo.note(id: noteID)?.pages.map { $0.map(\.content.plainText) } == [["One", "Two"], ["Next page"]])
    }
}

private extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
