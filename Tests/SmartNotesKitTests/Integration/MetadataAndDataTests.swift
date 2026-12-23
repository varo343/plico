import Foundation
import SwiftData
import Testing
@testable import SmartNotesKit

@MainActor
@Suite struct MetadataTests {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    private func makeModel(seed: Bool = true) throws -> (NotesModel, AppDependencies) {
        let deps = try AppDependencies.inMemory(seedSampleData: seed, now: start)
        let clock = TestClock(start)
        let notes = NotesModel(repository: deps.notes, settings: deps.settings, autosaveDelay: .seconds(60), now: { clock.now })
        notes.load()
        return (notes, deps)
    }

    @Test func settingDatesAndPriorityPersists() throws {
        let (notes, deps) = try makeModel()
        let reading = try #require(notes.activeNotes.first { $0.title == "Reading list" })
        let day = LocalDay.today()
        notes.setDueDate(day, for: reading.id)
        notes.setPriority(.high, for: reading.id)

        let stored = try #require(try deps.notes.note(id: reading.id))
        #expect(stored.dueDate == day && stored.priority == .high)
        #expect(stored.updatedAt == reading.updatedAt) // metadata isn't a content edit

        notes.setDueDate(nil, for: reading.id)
        notes.setPlannedDate(nil, for: reading.id)
        #expect(try deps.notes.note(id: reading.id)?.dueDate == nil)
    }

    @Test func metadataChangeDoesNotDisturbPendingEdits() throws {
        let (notes, deps) = try makeModel()
        let editor = try #require(notes.editor)
        editor.setTitle("Typed, not yet saved")
        notes.setPriority(.medium, for: editor.note.id)
        notes.flush()
        let stored = try #require(try deps.notes.note(id: editor.note.id))
        #expect(stored.title == "Typed, not yet saved" && stored.priority == .medium)
    }

    @Test func newNotesGetNoPriorityOrDates() throws {
        let (notes, _) = try makeModel(seed: false)
        notes.createNote()
        let created = try #require(notes.activeNotes.first)
        #expect(created.priority == .none && created.plannedDate == nil && created.dueDate == nil)
    }
}

@MainActor
@Suite struct DataManagementTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func exportWritesJsonAndMarkdownIncludingTrash() throws {
        let deps = try AppDependencies.inMemory(seedSampleData: true, now: now)
        let trashedID = try #require(try deps.notes.summaries(in: .active).first).id
        try deps.notes.moveToTrash(id: trashedID, at: now)
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("SNExport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }

        let result = try DataExporter.export(try deps.notes.allNotes(), into: parent, now: now)
        #expect(result.noteCount == 5)
        let markdown = try FileManager.default.contentsOfDirectory(atPath: result.folder.appendingPathComponent("Markdown").path)
        #expect(markdown.filter { $0.hasSuffix(".md") }.count == 4)
        let trash = try FileManager.default.contentsOfDirectory(atPath: result.folder.appendingPathComponent("Markdown/Trash").path)
        #expect(trash.count == 1)
        let json = try Data(contentsOf: result.folder.appendingPathComponent("notes.json"))
        #expect(String(decoding: json, as: UTF8.self).contains("\"format\" : \"smart-notes-export\""))

        // A second export never overwrites the first.
        let second = try DataExporter.export(try deps.notes.allNotes(), into: parent, now: now)
        #expect(second.folder != result.folder)
    }

    @Test func deleteAllDataRemovesEverything() throws {
        let deps = try AppDependencies.inMemory(seedSampleData: true, now: now)
        try deps.notes.moveToTrash(id: try #require(try deps.notes.summaries(in: .active).first).id, at: now)
        try deps.externalItems.upsert([ExternalItemDraft(
            key: ExternalItemKey(provider: .outlook, accountId: "a", externalId: "1"),
            subject: "s", preview: "p", receivedAt: now, importRule: "flagged")], syncedAt: now)
        var settings = deps.settings.load()
        settings.sortMode = .title
        deps.settings.save(settings)

        try deps.deleteAllData()
        #expect(try deps.notes.allNotes().isEmpty)
        #expect(try deps.externalItems.items(provider: .outlook, accountId: "a", includeDismissed: true).isEmpty)
        #expect(deps.settings.load() == .defaults)
        let orphanBlocks = try deps.modelContainer.mainContext.fetchCount(FetchDescriptor<BlockRecord>())
        #expect(orphanBlocks == 0)
    }
}
