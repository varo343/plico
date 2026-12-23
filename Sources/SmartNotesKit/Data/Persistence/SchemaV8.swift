import Foundation
import SwiftData

/// Persisted schema, version 8: adds a note's version history
/// (`NoteVersionRecord`, with the pictures it shows in `VersionImageRecord`)
/// and the link between a note and its shared copy on Plico Cloud
/// (`SharedNoteRecord`). Notes and blocks are unchanged from V7.
public enum SmartNotesSchemaV8: VersionedSchema {
    public static let versionIdentifier = Schema.Version(8, 0, 0)

    public static var models: [any PersistentModel.Type] {
        [NoteRecord.self, BlockRecord.self, ExternalItemRecord.self, IntegrationStateRecord.self,
         NoteVersionRecord.self, VersionImageRecord.self, SharedNoteRecord.self]
    }

    public typealias NoteRecord = SmartNotesSchemaV7.NoteRecord
    public typealias BlockRecord = SmartNotesSchemaV7.BlockRecord
    public typealias ExternalItemRecord = SmartNotesSchemaV7.ExternalItemRecord
    public typealias IntegrationStateRecord = SmartNotesSchemaV7.IntegrationStateRecord

    /// A note as it was at one moment: its title and blocks as a
    /// `NoteDocument` (pictures by ID, their bytes in `VersionImageRecord`).
    @Model
    public final class NoteVersionRecord {
        @Attribute(.unique) public var id: UUID
        public var noteID: UUID
        public var createdAt: Date
        /// Who made the changes that led to this version.
        public var authorName: String
        /// Their Plico Cloud account; nil for edits made signed out.
        public var authorID: String?
        /// `NoteDocument` JSON.
        public var documentData: Data

        public init(id: UUID, noteID: UUID, createdAt: Date, authorName: String, authorID: String?, documentData: Data) {
            self.id = id
            self.noteID = noteID
            self.createdAt = createdAt
            self.authorName = authorName
            self.authorID = authorID
            self.documentData = documentData
        }
    }

    /// A picture shown by one or more versions of a note, kept once.
    @Model
    public final class VersionImageRecord {
        /// `"<note id>/<image id>"`: a picture copied into another note is kept for each.
        @Attribute(.unique) public var key: String
        public var noteID: UUID
        public var imageID: UUID
        @Attribute(.externalStorage) public var data: Data

        public init(noteID: UUID, imageID: UUID, data: Data) {
            self.key = Self.key(noteID: noteID, imageID: imageID)
            self.noteID = noteID
            self.imageID = imageID
            self.data = data
        }

        public static func key(noteID: UUID, imageID: UUID) -> String {
            "\(noteID.uuidString)/\(imageID.uuidString)"
        }
    }

    /// A note shared on Plico Cloud: which version this Mac last saw, and the
    /// document it had then (the base both sides' changes are merged from).
    @Model
    public final class SharedNoteRecord {
        @Attribute(.unique) public var noteID: UUID
        public var ownerID: String
        /// The account that was signed in when the link was made.
        public var accountID: String
        public var remoteVersion: Int
        /// `NoteDocument` JSON of `remoteVersion`.
        public var baseDocument: Data
        /// IDs of the pictures already uploaded (JSON array).
        public var uploadedImagesData: Data
        public var lastSyncedAt: Date?

        public init(noteID: UUID, ownerID: String, accountID: String, remoteVersion: Int, baseDocument: Data,
                    uploadedImagesData: Data, lastSyncedAt: Date?) {
            self.noteID = noteID
            self.ownerID = ownerID
            self.accountID = accountID
            self.remoteVersion = remoteVersion
            self.baseDocument = baseDocument
            self.uploadedImagesData = uploadedImagesData
            self.lastSyncedAt = lastSyncedAt
        }
    }
}

/// Migration plan. Add a new schema version + a stage here when the schema changes,
/// together with a migration test using a fixture store of the previous version.
public enum SmartNotesMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] {
        [SmartNotesSchemaV1.self, SmartNotesSchemaV2.self, SmartNotesSchemaV3.self, SmartNotesSchemaV4.self, SmartNotesSchemaV5.self,
         SmartNotesSchemaV6.self, SmartNotesSchemaV7.self, SmartNotesSchemaV8.self]
    }

    public static var stages: [MigrationStage] {
        // Each version only adds optional columns or new models, so existing blocks simply
        // have no tag (V2), no nested text (V3), sit in the left column with no picture (V4),
        // pictures show at their own size (V5), no block is a table nor any item a work item (V6),
        // every block is on the note's first page (V7), and no note has history or is shared (V8).
        [
            .lightweight(fromVersion: SmartNotesSchemaV1.self, toVersion: SmartNotesSchemaV2.self),
            .lightweight(fromVersion: SmartNotesSchemaV2.self, toVersion: SmartNotesSchemaV3.self),
            .lightweight(fromVersion: SmartNotesSchemaV3.self, toVersion: SmartNotesSchemaV4.self),
            .lightweight(fromVersion: SmartNotesSchemaV4.self, toVersion: SmartNotesSchemaV5.self),
            .lightweight(fromVersion: SmartNotesSchemaV5.self, toVersion: SmartNotesSchemaV6.self),
            .lightweight(fromVersion: SmartNotesSchemaV6.self, toVersion: SmartNotesSchemaV7.self),
            .lightweight(fromVersion: SmartNotesSchemaV7.self, toVersion: SmartNotesSchemaV8.self),
        ]
    }
}

// Current-version aliases used by repositories.
public typealias NoteRecord = SmartNotesSchemaV8.NoteRecord
public typealias BlockRecord = SmartNotesSchemaV8.BlockRecord
public typealias ExternalItemRecord = SmartNotesSchemaV8.ExternalItemRecord
public typealias IntegrationStateRecord = SmartNotesSchemaV8.IntegrationStateRecord
public typealias NoteVersionRecord = SmartNotesSchemaV8.NoteVersionRecord
public typealias VersionImageRecord = SmartNotesSchemaV8.VersionImageRecord
public typealias SharedNoteRecord = SmartNotesSchemaV8.SharedNoteRecord
