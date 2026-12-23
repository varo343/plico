import Foundation
import SwiftData

@MainActor
public final class SwiftDataNoteHistoryRepository: NoteHistoryRepository {
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }
    /// Pictures already kept for each note: checked on every version, read once.
    private var storedImages: [UUID: Set<UUID>] = [:]

    public init(container: ModelContainer) {
        self.container = container
    }

    public func versions(of noteID: UUID) throws -> [NoteVersionSummary] {
        try context.fetch(descriptor(noteID)).map(Self.summary)
    }

    public func version(id: UUID) throws -> NoteVersion? {
        guard let record = try record(id: id) else { return nil }
        let document = try NoteDocument.decode(record.documentData)
        let noteID = record.noteID
        let images = try context.fetch(FetchDescriptor<VersionImageRecord>(predicate: #Predicate { $0.noteID == noteID }))
        let byID = Dictionary(images.map { ($0.imageID, $0) }, uniquingKeysWith: { first, _ in first })
        return NoteVersion(
            summary: Self.summary(record), title: document.title,
            blocks: document.noteBlocks { id in byID[id].map { NoteImage(storedData: $0.data, id: id) } }
        )
    }

    public func document(ofVersion id: UUID) throws -> NoteDocument? {
        try record(id: id).map { try NoteDocument.decode($0.documentData) }
    }

    @discardableResult
    public func record(noteID: UUID, document: NoteDocument, images: [UUID: NoteImage], author: NoteAuthor,
                       at date: Date, replacing: UUID?) throws -> UUID {
        let data = try document.encoded()
        try keepImages(document.imageIDs, of: noteID, from: images)
        if let replacing, let existing = try record(id: replacing) {
            existing.documentData = data
            existing.createdAt = date
            existing.authorName = author.name
            existing.authorID = author.id
            try context.save()
            return existing.id
        }
        let record = NoteVersionRecord(id: UUID(), noteID: noteID, createdAt: date, authorName: author.name,
                                       authorID: author.id, documentData: data)
        context.insert(record)
        try context.save()
        return record.id
    }

    public func prune(noteID: UUID, keeping: Int) throws {
        let all = try context.fetch(descriptor(noteID))
        guard all.count > keeping else { return }
        all.dropFirst(keeping).forEach(context.delete)
        var shown = Set<UUID>()
        for record in all.prefix(keeping) {
            shown.formUnion((try? NoteDocument.decode(record.documentData))?.imageIDs ?? [])
        }
        let images = try context.fetch(FetchDescriptor<VersionImageRecord>(predicate: #Predicate { $0.noteID == noteID }))
        for image in images where !shown.contains(image.imageID) {
            context.delete(image)
            storedImages[noteID]?.remove(image.imageID)
        }
        try context.save()
    }

    public func deleteHistory(of noteID: UUID) throws {
        try context.fetch(descriptor(noteID)).forEach(context.delete)
        try context.fetch(FetchDescriptor<VersionImageRecord>(predicate: #Predicate { $0.noteID == noteID })).forEach(context.delete)
        storedImages[noteID] = nil
        try context.save()
    }

    // MARK: Private

    private func keepImages(_ ids: Set<UUID>, of noteID: UUID, from images: [UUID: NoteImage]) throws {
        guard !ids.isEmpty else { return }
        if storedImages[noteID] == nil {
            let stored = try context.fetch(FetchDescriptor<VersionImageRecord>(predicate: #Predicate { $0.noteID == noteID }))
            storedImages[noteID] = Set(stored.map(\.imageID))
        }
        for id in ids where storedImages[noteID]?.contains(id) == false {
            guard let image = images[id] else { continue }
            context.insert(VersionImageRecord(noteID: noteID, imageID: id, data: image.data))
            storedImages[noteID]?.insert(id)
        }
    }

    private func record(id: UUID) throws -> NoteVersionRecord? {
        var descriptor = FetchDescriptor<NoteVersionRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func descriptor(_ noteID: UUID) -> FetchDescriptor<NoteVersionRecord> {
        FetchDescriptor(predicate: #Predicate { $0.noteID == noteID }, sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
    }

    private static func summary(_ record: NoteVersionRecord) -> NoteVersionSummary {
        NoteVersionSummary(id: record.id, noteID: record.noteID, createdAt: record.createdAt,
                           author: NoteAuthor(id: record.authorID, name: record.authorName))
    }
}
