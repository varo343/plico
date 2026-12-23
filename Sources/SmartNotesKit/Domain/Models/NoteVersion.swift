import Foundation

/// Who made a change: the Plico Cloud account (when signed in) and the name shown.
public struct NoteAuthor: Hashable, Sendable, Codable {
    public var id: String?
    public var name: String

    public init(id: String? = nil, name: String) {
        self.id = id
        self.name = name
    }

    /// Two authors are the same person when their accounts match (names can change).
    public func isSamePerson(as other: NoteAuthor) -> Bool {
        if let id, let otherID = other.id { return id == otherID }
        return id == nil && other.id == nil && name == other.name
    }
}

/// One entry of a note's version history.
public struct NoteVersionSummary: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let noteID: UUID
    public let createdAt: Date
    public let author: NoteAuthor

    public init(id: UUID, noteID: UUID, createdAt: Date, author: NoteAuthor) {
        self.id = id
        self.noteID = noteID
        self.createdAt = createdAt
        self.author = author
    }
}

/// A note as it was in one version.
public struct NoteVersion: Hashable, Sendable {
    public let summary: NoteVersionSummary
    public let title: String
    public let blocks: [NoteBlock]

    public init(summary: NoteVersionSummary, title: String, blocks: [NoteBlock]) {
        self.summary = summary
        self.title = title
        self.blocks = blocks
    }
}

@MainActor
public protocol NoteHistoryRepository: AnyObject {
    /// Newest first.
    func versions(of noteID: UUID) throws -> [NoteVersionSummary]
    func version(id: UUID) throws -> NoteVersion?
    /// The document of a version, without reading its pictures.
    func document(ofVersion id: UUID) throws -> NoteDocument?
    /// Adds a version, or rewrites `replacing` (the same person still editing).
    @discardableResult
    func record(noteID: UUID, document: NoteDocument, images: [UUID: NoteImage], author: NoteAuthor,
                at date: Date, replacing: UUID?) throws -> UUID
    /// Deletes all but the newest `keeping` versions, and the pictures only they showed.
    func prune(noteID: UUID, keeping: Int) throws
    func deleteHistory(of noteID: UUID) throws
}
