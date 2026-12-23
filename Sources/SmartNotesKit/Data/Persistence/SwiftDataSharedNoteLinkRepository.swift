import Foundation
import SwiftData

@MainActor
public final class SwiftDataSharedNoteLinkRepository: SharedNoteLinkRepository {
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }

    public init(container: ModelContainer) {
        self.container = container
    }

    public func link(for noteID: UUID) throws -> SharedNoteLink? {
        try record(noteID).flatMap(Self.link)
    }

    public func allLinks() throws -> [SharedNoteLink] {
        try context.fetch(FetchDescriptor<SharedNoteRecord>()).compactMap(Self.link)
    }

    public func save(_ link: SharedNoteLink) throws {
        let base = try link.base.encoded()
        let uploaded = try JSONEncoder().encode(link.uploadedImages.sorted { $0.uuidString < $1.uuidString })
        if let record = try record(link.noteID) {
            record.ownerID = link.ownerID
            record.accountID = link.accountID
            record.remoteVersion = link.remoteVersion
            record.baseDocument = base
            record.uploadedImagesData = uploaded
            record.lastSyncedAt = link.lastSyncedAt
        } else {
            context.insert(SharedNoteRecord(noteID: link.noteID, ownerID: link.ownerID, accountID: link.accountID,
                                            remoteVersion: link.remoteVersion, baseDocument: base,
                                            uploadedImagesData: uploaded, lastSyncedAt: link.lastSyncedAt))
        }
        try context.save()
    }

    public func deleteLink(for noteID: UUID) throws {
        guard let record = try record(noteID) else { return }
        context.delete(record)
        try context.save()
    }

    private func record(_ noteID: UUID) throws -> SharedNoteRecord? {
        var descriptor = FetchDescriptor<SharedNoteRecord>(predicate: #Predicate { $0.noteID == noteID })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private static func link(_ record: SharedNoteRecord) -> SharedNoteLink? {
        guard let base = try? NoteDocument.decode(record.baseDocument) else { return nil }
        let uploaded = (try? JSONDecoder().decode([UUID].self, from: record.uploadedImagesData)) ?? []
        return SharedNoteLink(noteID: record.noteID, ownerID: record.ownerID, accountID: record.accountID,
                              remoteVersion: record.remoteVersion, base: base, uploadedImages: Set(uploaded),
                              lastSyncedAt: record.lastSyncedAt)
    }
}
