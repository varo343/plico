import Foundation
import SwiftData

/// Persisted schema, version 6: adds `BlockRecord.tableData` (a table
/// block's grid) and `ExternalItemRecord.detailsData` (an Azure DevOps work
/// item's fields).
///
/// The integration state model is shared with V1.
public enum SmartNotesSchemaV6: VersionedSchema {
    public static let versionIdentifier = Schema.Version(6, 0, 0)

    public static var models: [any PersistentModel.Type] {
        [NoteRecord.self, BlockRecord.self, ExternalItemRecord.self, IntegrationStateRecord.self]
    }

    public typealias IntegrationStateRecord = SmartNotesSchemaV1.IntegrationStateRecord

    @Model
    public final class NoteRecord {
        @Attribute(.unique) public var id: UUID
        public var title: String
        public var createdAt: Date
        public var updatedAt: Date
        public var isPinned: Bool
        public var deletedAt: Date?
        public var priorityRaw: String
        public var plannedDay: String?
        public var dueDay: String?
        public var manualRank: String
        public var sourceExternalItemId: UUID?
        /// Folded title + body text, rebuilt on every save.
        public var searchText: String
        /// Single-line body preview, rebuilt on every save.
        public var previewText: String
        /// Title or first-line fallback, rebuilt on every save.
        public var displayTitle: String
        @Relationship(deleteRule: .cascade, inverse: \BlockRecord.note)
        public var blocks: [BlockRecord] = []

        public init(
            id: UUID, title: String, createdAt: Date, updatedAt: Date, isPinned: Bool,
            deletedAt: Date?, priorityRaw: String, plannedDay: String?, dueDay: String?,
            manualRank: String, sourceExternalItemId: UUID?, searchText: String, previewText: String,
            displayTitle: String
        ) {
            self.id = id
            self.title = title
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.isPinned = isPinned
            self.deletedAt = deletedAt
            self.priorityRaw = priorityRaw
            self.plannedDay = plannedDay
            self.dueDay = dueDay
            self.manualRank = manualRank
            self.sourceExternalItemId = sourceExternalItemId
            self.searchText = searchText
            self.previewText = previewText
            self.displayTitle = displayTitle
        }
    }

    @Model
    public final class BlockRecord {
        @Attribute(.unique) public var id: UUID
        public var typeRaw: String
        public var rank: String
        /// `RichText` JSON payload (versioned).
        public var contentData: Data
        public var isChecked: Bool
        public var indentLevel: Int
        /// `BlockTag.storageValue`; nil when the block has no tag.
        public var tagRaw: String?
        /// Nested text as a `RichText` JSON payload; nil when the block has none.
        public var detailData: Data?
        /// The block's column; nil is the left one (0).
        public var columnIndex: Int?
        /// An image block's picture, kept beside the store rather than in it.
        @Attribute(.externalStorage) public var imageData: Data?
        /// `NoteImage.id`: lets saving skip unchanged pictures without reading them.
        public var imageID: UUID?
        /// The width an image block is shown at, in points; nil is its own size.
        public var imageWidth: Double?
        /// A table block's grid as a `NoteTable` JSON payload (versioned); nil otherwise.
        public var tableData: Data?
        public var note: NoteRecord?

        public init(
            id: UUID, typeRaw: String, rank: String, contentData: Data, isChecked: Bool, indentLevel: Int,
            tagRaw: String? = nil, detailData: Data? = nil, columnIndex: Int? = nil, imageData: Data? = nil, imageID: UUID? = nil,
            imageWidth: Double? = nil, tableData: Data? = nil
        ) {
            self.id = id
            self.typeRaw = typeRaw
            self.rank = rank
            self.contentData = contentData
            self.isChecked = isChecked
            self.indentLevel = indentLevel
            self.tagRaw = tagRaw
            self.detailData = detailData
            self.columnIndex = columnIndex
            self.imageData = imageData
            self.imageID = imageID
            self.imageWidth = imageWidth
            self.tableData = tableData
        }
    }

    @Model
    public final class ExternalItemRecord {
        @Attribute(.unique) public var id: UUID
        /// `ExternalItemKey.storageKey`; enforces dedupe at the store level too.
        @Attribute(.unique) public var dedupeKey: String
        public var providerRaw: String
        public var accountId: String
        public var externalId: String
        public var internetMessageId: String?
        public var subject: String
        public var senderName: String?
        public var senderAddress: String?
        public var preview: String
        public var receivedAt: Date
        public var webUrlString: String?
        public var isDismissedLocally: Bool
        public var isSeenLocally: Bool
        public var importRule: String
        public var lastSyncedAt: Date
        /// Provider-specific fields (`WorkItemInfo` JSON for Azure DevOps); nil for emails.
        public var detailsData: Data?

        public init(
            id: UUID, dedupeKey: String, providerRaw: String, accountId: String, externalId: String,
            internetMessageId: String?, subject: String, senderName: String?, senderAddress: String?,
            preview: String, receivedAt: Date, webUrlString: String?, isDismissedLocally: Bool,
            isSeenLocally: Bool, importRule: String, lastSyncedAt: Date, detailsData: Data? = nil
        ) {
            self.id = id
            self.dedupeKey = dedupeKey
            self.providerRaw = providerRaw
            self.accountId = accountId
            self.externalId = externalId
            self.internetMessageId = internetMessageId
            self.subject = subject
            self.senderName = senderName
            self.senderAddress = senderAddress
            self.preview = preview
            self.receivedAt = receivedAt
            self.webUrlString = webUrlString
            self.isDismissedLocally = isDismissedLocally
            self.isSeenLocally = isSeenLocally
            self.importRule = importRule
            self.lastSyncedAt = lastSyncedAt
            self.detailsData = detailsData
        }
    }
}
