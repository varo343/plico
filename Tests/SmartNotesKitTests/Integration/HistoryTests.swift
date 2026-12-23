import Foundation
import SwiftData
import Testing
@testable import SmartNotesKit

/// The document format behind history and sharing, and merging two people's changes.
@Suite struct NoteDocumentTests {
    @Test func aDocumentKeepsEverythingButThePicturesBytes() throws {
        let photo = TestImages.image(), inCell = TestImages.image(width: 12, height: 8)
        var table = NoteTable(rows: [[RichText(plain: "A"), RichText(plain: "B")], [RichText(plain: "1"), RichText(plain: "2")]],
                              alignments: [.leading, .trailing])
        table.addImages([inCell], row: 1, column: 0)
        let blocks = [
            NoteBlock(type: .heading1, rank: "a", content: RichText(runs: [TextRun("Big", marks: [.bold])])),
            NoteBlock(type: .checklistItem, rank: "b", content: RichText(plain: "Do it"), isChecked: true, indentLevel: 2,
                      tag: .priority(.high), detail: RichText(plain: "Nested")),
            NoteBlock(type: .image, rank: "c", content: RichText(plain: "Caption"), column: 1, image: photo, imageWidth: 200),
            NoteBlock(type: .table, rank: "a", table: table, page: 2),
        ]
        let document = NoteDocument(title: "Title", blocks: blocks)
        #expect(document.imageIDs == [photo.id, inCell.id])

        let decoded = try NoteDocument.decode(try document.encoded())
        #expect(decoded == document)
        let images = NoteDocument.images(in: blocks)
        #expect(decoded.noteBlocks { images[$0] } == Note.ordered(blocks))
        // A picture it can't find is left out; the block stays.
        let withoutPictures = decoded.noteBlocks { _ in nil }
        #expect(withoutPictures.count == 4 && withoutPictures.allSatisfy { $0.image == nil })
        #expect(withoutPictures.first { $0.type == .table }?.table?.images(row: 1, column: 0).isEmpty == true)
    }

    private func doc(_ rows: [(UUID, String, String)], title: String = "T") -> NoteDocument {
        NoteDocument(title: title, blocks: rows.map { NoteBlock(id: $0.0, rank: $0.1, content: RichText(plain: $0.2)) })
    }

    @Test func changesToDifferentRowsAreBothKept() {
        let a = UUID(), b = UUID(), c = UUID()
        let base = doc([(a, "a", "One"), (b, "b", "Two"), (c, "c", "Three")])
        let mine = doc([(a, "a", "One, edited here"), (b, "b", "Two"), (c, "c", "Three")])
        let theirs = doc([(a, "a", "One"), (b, "b", "Two"), (c, "c", "Three, edited there")], title: "New title")
        let merged = NoteMerge.merge(base: base, local: mine, remote: theirs)
        #expect(merged.blocks.map(\.content.plainText) == ["One, edited here", "Two", "Three, edited there"])
        #expect(merged.title == "New title")
    }

    @Test func aRowBothChangedKeepsThisMacsChange() {
        let a = UUID()
        let merged = NoteMerge.merge(base: doc([(a, "a", "One")]), local: doc([(a, "a", "Mine")]),
                                     remote: doc([(a, "a", "Theirs")], title: "T"))
        #expect(merged.blocks.map(\.content.plainText) == ["Mine"])
    }

    @Test func addedRowsComeFromBothSidesAndDeletionsWinOverNothing() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
        let base = doc([(a, "a", "Keep"), (b, "b", "Deleted there"), (c, "c", "Deleted here, changed there")])
        let mine = doc([(a, "a", "Keep"), (b, "b", "Deleted there"), (d, "ab", "Added here")])
        let theirs = doc([(a, "a", "Keep"), (c, "c", "Changed there"), (e, "d", "Added there")])
        let merged = NoteMerge.merge(base: base, local: mine, remote: theirs)
        #expect(merged.blocks.map(\.content.plainText) == ["Keep", "Added here", "Changed there", "Added there"])
    }

    @Test func rowsAddedAtTheSamePlaceGetTheirOwnRanks() {
        let a = UUID(), mine = UUID(), theirs = UUID()
        let base = doc([(a, "a", "First")])
        let merged = NoteMerge.merge(base: base, local: doc([(a, "a", "First"), (mine, "b", "Mine")]),
                                     remote: doc([(a, "a", "First"), (theirs, "b", "Theirs")]))
        #expect(merged.blocks.count == 3)
        #expect(Set(merged.blocks.map(\.rank)).count == 3)
        #expect(merged.blocks.first?.content.plainText == "First")
    }

    @Test func pagesStayNumberedWithoutGaps() {
        let a = UUID(), b = UUID()
        let blocks = [NoteBlock(id: a, rank: "a", content: RichText(plain: "Page one")),
                      NoteBlock(id: b, rank: "a", content: RichText(plain: "Page three"), page: 2)]
        let merged = NoteMerge.tidy(NoteDocument(title: "", blocks: blocks).blocks)
        #expect(merged.map { $0.page ?? 0 } == [0, 1])
    }
}

/// A note's version history: written while editing, newest 50 kept.
@MainActor
@Suite struct NoteHistoryTests {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)
    private let me = NoteAuthor(id: "me", name: "Alex")
    private let giulia = NoteAuthor(id: "giulia", name: "Giulia")

    private func setUp() throws -> (NoteHistoryRecorder, AppDependencies, TestClock) {
        let deps = try AppDependencies.inMemory()
        let clock = TestClock(start)
        return (NoteHistoryRecorder(repository: deps.history, delay: .milliseconds(1), now: { clock.now }), deps, clock)
    }

    /// The same row each time, with this text: as the editor saves it.
    private let rowID = UUID()

    private func note(_ id: UUID, _ text: String, image: NoteImage? = nil) -> Note {
        Note(id: id, title: "Plan", createdAt: start, updatedAt: start, manualRank: "i",
             blocks: [NoteBlock(id: rowID, type: image == nil ? .paragraph : .image, rank: "a", content: RichText(plain: text), image: image)])
    }

    private func texts(_ deps: AppDependencies, _ id: UUID) throws -> [String] {
        try deps.history.versions(of: id).map { try #require(try deps.history.version(id: $0.id)).blocks.map(\.content.plainText).joined() }
    }

    @Test func editingForAWhileMakesOneVersionAndTheNoteAsOpenedComesFirst() throws {
        let (recorder, deps, clock) = try setUp()
        let id = UUID()
        recorder.noteOpened(note(id, "Before"))
        for text in ["B", "Be", "Bef"] {
            clock.advance(30)
            recorder.noteSaved(note(id, text), by: me)
            recorder.flush()
        }
        #expect(try texts(deps, id) == ["Bef", "Before"])
        #expect(try deps.history.versions(of: id).map(\.author.name) == ["Alex", "Alex"])

        // A pause, then more: a new version.
        clock.advance(NoteHistoryRecorder.pauseLength + 1)
        recorder.noteSaved(note(id, "After the pause"), by: me)
        recorder.flush()
        #expect(try texts(deps, id) == ["After the pause", "Bef", "Before"])

        // Nothing changed: nothing added.
        clock.advance(600)
        recorder.noteSaved(note(id, "After the pause"), by: me)
        recorder.flush()
        #expect(try deps.history.versions(of: id).count == 3)
    }

    @Test func someoneElsesChangesAreAVersionOfTheirOwn() throws {
        let (recorder, deps, clock) = try setUp()
        let id = UUID()
        recorder.noteSaved(note(id, "Mine"), by: me)
        recorder.flush()
        clock.advance(10)
        // Their change landed (the editor saved it, then it was recorded as theirs).
        recorder.noteSaved(note(id, "Theirs"), by: me)
        recorder.record(note(id, "Theirs"), by: giulia, at: clock.now)
        clock.advance(10)
        recorder.noteSaved(note(id, "Mine again"), by: me)
        recorder.flush()
        let versions = try deps.history.versions(of: id)
        #expect(versions.map(\.author.name) == ["Alex", "Giulia", "Alex"])
        #expect(try texts(deps, id) == ["Mine again", "Theirs", "Mine"])
    }

    @Test func onlyTheNewestFiftyAreKeptWithTheirPictures() async throws {
        let (recorder, deps, clock) = try setUp()
        let id = UUID()
        let oldPicture = TestImages.image(), newPicture = TestImages.image(width: 10, height: 10)
        for index in 0..<55 {
            clock.advance(NoteHistoryRecorder.sessionLength + 1)
            recorder.noteSaved(note(id, "Version \(index)", image: index < 3 ? oldPicture : newPicture), by: me)
            recorder.flush()
        }
        let versions = try deps.history.versions(of: id)
        #expect(versions.count == NoteHistoryRecorder.maxVersions)
        #expect(try texts(deps, id).first == "Version 54" && texts(deps, id).last == "Version 5")
        let latest = try #require(try deps.history.version(id: versions[0].id))
        #expect(latest.blocks.first?.image == newPicture)
        // The old picture went with the versions that showed it.
        let pictures = try deps.modelContainer.mainContext.fetch(FetchDescriptor<VersionImageRecord>())
        #expect(pictures.map(\.imageID) == [newPicture.id])
    }

    @Test func savesAreGatheredBeforeAVersionIsWritten() async throws {
        let deps = try AppDependencies.inMemory()
        let recorder = NoteHistoryRecorder(repository: deps.history, delay: .milliseconds(30))
        let id = UUID()
        recorder.noteSaved(note(id, "One"), by: me)
        recorder.noteSaved(note(id, "Two"), by: me)
        #expect(try deps.history.versions(of: id).isEmpty)
        for _ in 0..<100 where try deps.history.versions(of: id).isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(try texts(deps, id) == ["Two"])
    }

    @Test func deletingANoteForGoodDeletesItsHistory() throws {
        let (recorder, deps, _) = try setUp()
        let saved = note(UUID(), "Text", image: TestImages.image())
        try deps.notes.save(saved)
        recorder.noteSaved(saved, by: me)
        recorder.flush()
        #expect(try deps.history.versions(of: saved.id).count == 1)
        try deps.notes.moveToTrash(id: saved.id, at: start)
        try deps.notes.deletePermanently(id: saved.id)
        #expect(try deps.history.versions(of: saved.id).isEmpty)
        #expect(try deps.modelContainer.mainContext.fetch(FetchDescriptor<VersionImageRecord>()).isEmpty)
    }

    @Test func restoringAVersionIsOneUndoStep() throws {
        let deps = try AppDependencies.inMemory()
        let original = Note(title: "Now", createdAt: start, manualRank: "i",
                            blocks: [NoteBlock(rank: "a", content: RichText(plain: "Current text"))])
        try deps.notes.save(original)
        let editor = NoteEditorModel(note: original, repository: deps.notes, autosaveDelay: .seconds(60))
        editor.restoreVersion(title: "Then", blocks: [
            NoteBlock(rank: "a", content: RichText(plain: "Old page one")),
            NoteBlock(rank: "a", content: RichText(plain: "Old page two"), page: 1),
        ])
        #expect(editor.note.title == "Then" && editor.pageCount == 2 && editor.currentPage == 0)
        #expect(editor.note.blocks.map(\.content.plainText) == ["Old page one"])
        editor.flush()
        #expect(try deps.notes.note(id: original.id)?.pages.count == 2)
        editor.undo()
        #expect(editor.note.title == "Now" && editor.pageCount == 1)
        #expect(editor.note.blocks.map(\.content.plainText) == ["Current text"])
    }

    /// A store written by the previous version (schema V7) opens, with no history yet.
    @Test func migratesAVersion7Store() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("SmartNotes.store")
        let noteID = UUID()
        do {
            let schema = Schema(versionedSchema: SmartNotesSchemaV7.self)
            let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
            let context = ModelContext(container)
            let record = SmartNotesSchemaV7.NoteRecord(
                id: noteID, title: "Old", createdAt: start, updatedAt: start, isPinned: false, deletedAt: nil,
                priorityRaw: "none", plannedDay: nil, dueDay: nil, manualRank: Rank.initial, sourceExternalItemId: nil,
                searchText: "old", previewText: "", displayTitle: "Old"
            )
            context.insert(record)
            let block = SmartNotesSchemaV7.BlockRecord(
                id: UUID(), typeRaw: BlockType.paragraph.rawValue, rank: "a", contentData: try RichText(plain: "Kept").encodedData(),
                isChecked: false, indentLevel: 0, pageIndex: 1
            )
            context.insert(block)
            block.note = record
            try context.save()
        }
        let container = try PersistenceController.makeContainer(.onDisk(url))
        let note = try #require(try SwiftDataNoteRepository(container: container).note(id: noteID))
        #expect(note.blocks.map(\.content.plainText) == ["Kept"] && note.blocks.first?.page == 1)
        let history = SwiftDataNoteHistoryRepository(container: container)
        #expect(try history.versions(of: noteID).isEmpty)
        try history.record(noteID: noteID, document: NoteDocument(note), images: [:], author: me, at: start, replacing: nil)
        #expect(try history.versions(of: noteID).count == 1)
        #expect(try SwiftDataSharedNoteLinkRepository(container: container).allLinks().isEmpty)
    }
}
