import Foundation

public enum ExternalProvider: String, Codable, CaseIterable, Sendable {
    case outlook
    /// Work items (User Stories) from Azure DevOps, written to the mentions
    /// folder by Claude through the Azure DevOps MCP server (see `MentionsFolder`).
    case azureDevOps
}

/// An Azure DevOps work item's fields, kept with its `ExternalItem` (whose
/// `subject` is the title, `preview` the latest mention or the description,
/// `receivedAt` when it last concerned you, `webUrl` its page).
public struct WorkItemInfo: Codable, Hashable, Sendable {
    public var id: Int
    /// "User Story", "Bug", "Task"…
    public var type: String
    /// "New", "Active", "Resolved"… as named by the project's process.
    public var state: String
    public var project: String?
    /// The sprint: the last part of the iteration path ("Sprint 42").
    public var iteration: String?
    public var areaPath: String?
    /// 1 (highest) to 4.
    public var priority: Int?
    public var storyPoints: Double?
    public var tags: [String]
    public var assignedTo: String?
    /// Why it is listed: assigned to you, @mentioned, or both.
    public var isAssignedToMe: Bool
    public var isMentioned: Bool
    public var mentionedBy: String?
    public var mentionedAt: Date?
    public var changedAt: Date?

    public init(
        id: Int, type: String, state: String, project: String? = nil, iteration: String? = nil, areaPath: String? = nil,
        priority: Int? = nil, storyPoints: Double? = nil, tags: [String] = [], assignedTo: String? = nil,
        isAssignedToMe: Bool, isMentioned: Bool, mentionedBy: String? = nil, mentionedAt: Date? = nil, changedAt: Date? = nil
    ) {
        self.id = id
        self.type = type
        self.state = state
        self.project = project
        self.iteration = iteration
        self.areaPath = areaPath
        self.priority = priority
        self.storyPoints = storyPoints
        self.tags = tags
        self.assignedTo = assignedTo
        self.isAssignedToMe = isAssignedToMe
        self.isMentioned = isMentioned
        self.mentionedBy = mentionedBy
        self.mentionedAt = mentionedAt
        self.changedAt = changedAt
    }

    /// "Assigned to you", "Mentions you" or both.
    public var reason: String {
        switch (isAssignedToMe, isMentioned) {
        case (true, true): "Assigned · mentions you"
        case (true, false): "Assigned to you"
        default: "Mentions you"
        }
    }

    /// States in which there's nothing left to do (they sort last).
    public var isDone: Bool {
        ["resolved", "closed", "done", "completed", "removed"].contains(state.lowercased())
    }

    public func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(from data: Data) throws -> WorkItemInfo {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(WorkItemInfo.self, from: data)
    }
}

/// Read-only item imported from an external source (an Outlook message, an
/// Azure DevOps work item).
/// Not a `Note`: the user explicitly creates a note from it.
public struct ExternalItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var provider: ExternalProvider
    public var accountId: String
    /// Provider ID; immutable Graph IDs preferred.
    public var externalId: String
    public var internetMessageId: String?
    public var subject: String
    public var senderName: String?
    public var senderAddress: String?
    public var preview: String
    public var receivedAt: Date
    public var webUrl: URL?
    public var isDismissedLocally: Bool
    public var isSeenLocally: Bool
    /// Which rule matched, e.g. "flagged". Shown so users know why it appeared.
    public var importRule: String
    public var lastSyncedAt: Date
    /// An Azure DevOps work item's fields; nil for emails.
    public var workItem: WorkItemInfo?

    public init(
        id: UUID = UUID(), provider: ExternalProvider, accountId: String, externalId: String,
        internetMessageId: String? = nil, subject: String, senderName: String? = nil,
        senderAddress: String? = nil, preview: String, receivedAt: Date, webUrl: URL? = nil,
        isDismissedLocally: Bool = false, isSeenLocally: Bool = false, importRule: String,
        lastSyncedAt: Date, workItem: WorkItemInfo? = nil
    ) {
        self.id = id
        self.provider = provider
        self.accountId = accountId
        self.externalId = externalId
        self.internetMessageId = internetMessageId
        self.subject = subject
        self.senderName = senderName
        self.senderAddress = senderAddress
        self.preview = preview
        self.receivedAt = receivedAt
        self.webUrl = webUrl
        self.isDismissedLocally = isDismissedLocally
        self.isSeenLocally = isSeenLocally
        self.importRule = importRule
        self.lastSyncedAt = lastSyncedAt
        self.workItem = workItem
    }

    public var dedupeKey: ExternalItemKey {
        ExternalItemKey(provider: provider, accountId: accountId, externalId: externalId)
    }
}

/// Unique composite key `(provider, accountId, externalId)`.
public struct ExternalItemKey: Hashable, Sendable {
    public var provider: ExternalProvider
    public var accountId: String
    public var externalId: String

    public init(provider: ExternalProvider, accountId: String, externalId: String) {
        self.provider = provider
        self.accountId = accountId
        self.externalId = externalId
    }

    /// Stable string form used as the persisted unique attribute.
    public var storageKey: String {
        // Length-prefixed so separators inside IDs can't create collisions.
        "\(provider.rawValue)|\(accountId.count):\(accountId)|\(externalId)"
    }
}

/// Remote fields of an item as fetched from the provider. Local-only state
/// (dismissed/seen) is deliberately absent so syncing never overwrites it.
public struct ExternalItemDraft: Hashable, Sendable {
    public var key: ExternalItemKey
    public var internetMessageId: String?
    public var subject: String
    public var senderName: String?
    public var senderAddress: String?
    public var preview: String
    public var receivedAt: Date
    public var webUrl: URL?
    public var importRule: String
    public var workItem: WorkItemInfo?

    public init(
        key: ExternalItemKey, internetMessageId: String? = nil, subject: String,
        senderName: String? = nil, senderAddress: String? = nil, preview: String,
        receivedAt: Date, webUrl: URL? = nil, importRule: String, workItem: WorkItemInfo? = nil
    ) {
        self.key = key
        self.internetMessageId = internetMessageId
        self.subject = subject
        self.senderName = senderName
        self.senderAddress = senderAddress
        self.preview = preview
        self.receivedAt = receivedAt
        self.webUrl = webUrl
        self.importRule = importRule
        self.workItem = workItem
    }
}

public enum SyncStatus: String, Codable, Sendable {
    case idle, syncing, error, reauthRequired
}

/// Sync bookkeeping for one connected account.
public struct IntegrationState: Hashable, Sendable {
    public var provider: ExternalProvider
    public var accountId: String
    public var lastSyncAt: Date?
    /// Sensitive operational metadata; never logged.
    public var deltaLink: String?
    public var syncStatus: SyncStatus
    /// Redacted, user-presentable error. Never contains tokens.
    public var lastError: String?

    public init(
        provider: ExternalProvider, accountId: String, lastSyncAt: Date? = nil,
        deltaLink: String? = nil, syncStatus: SyncStatus = .idle, lastError: String? = nil
    ) {
        self.provider = provider
        self.accountId = accountId
        self.lastSyncAt = lastSyncAt
        self.deltaLink = deltaLink
        self.syncStatus = syncStatus
        self.lastError = lastError
    }
}
