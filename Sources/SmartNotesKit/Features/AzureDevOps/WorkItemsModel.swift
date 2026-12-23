import Foundation
import Observation

/// Azure DevOps, read directly with a personal access token: the User Stories
/// assigned to you or that @mention you go to Mentions, and each new one can
/// become a note. Checks on launch, every ten minutes and when Plico comes back
/// to the front. Never writes to Azure DevOps.
@MainActor
@Observable
public final class WorkItemsModel {
    public enum Status: Equatable, Sendable {
        case notConnected
        case connecting
        case syncing
        case ready
        case offline
        case failed(String)
    }

    public private(set) var status: Status = .notConnected
    public private(set) var organization: AzureDevOpsOrganization?
    public private(set) var identity: AzureDevOpsIdentity?
    public private(set) var lastCheckAt: Date?
    public var isConnected: Bool { identity != nil && organization != nil }

    /// The last check's descriptions and acceptance criteria, for the note you
    /// make from a story in Mentions (they aren't kept with the list).
    @ObservationIgnored private var details: [String: FetchedWorkItem] = [:]
    /// The list in Mentions has changed.
    @ObservationIgnored var onChecked: ((Date?) -> Void)?

    @ObservationIgnored private let repository: ExternalItemRepository
    @ObservationIgnored private let preferences: AzureDevOpsPreferences
    @ObservationIgnored private let tokens: TokenStore
    @ObservationIgnored private let transport: HTTPTransport
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    static let tokenAccount = "personal-access-token"

    public init(repository: ExternalItemRepository, preferences: AzureDevOpsPreferences, tokens: TokenStore,
                transport: HTTPTransport, pollInterval: Duration = .seconds(600), now: @escaping () -> Date = Date.init) {
        self.repository = repository
        self.preferences = preferences
        self.tokens = tokens
        self.transport = transport
        self.pollInterval = pollInterval
        self.now = now
        preferences.forgetAutomaticNotes()
        self.organization = preferences.organization()
        self.identity = preferences.identity()
        self.lastCheckAt = preferences.checkedAt()
        if isConnected { status = .ready }
    }

    // MARK: Connection

    /// Checks the token, keeps it in the Keychain and looks for work items.
    /// Returns what went wrong, or nil.
    @discardableResult
    public func connect(organization text: String, token: String) async -> String? {
        guard let organization = AzureDevOpsOrganization(text) else {
            return "That isn't an Azure DevOps organization. Paste its address, like https://dev.azure.com/your-org."
        }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return "Paste the personal access token." }
        status = .connecting
        do {
            let identity = try await AzureDevOpsClient(organization: organization, token: token, transport: transport).identity()
            try tokens.save(OAuthTokens(accessToken: token, refreshToken: nil, expiresAt: .distantFuture), account: Self.tokenAccount)
            self.organization = organization
            self.identity = identity
            preferences.save(organization: organization, identity: identity)
            status = .ready
            start()
            await refresh()
            return nil
        } catch {
            status = isConnected ? .ready : .notConnected
            return error.localizedDescription
        }
    }

    /// Forgets the token; the User Stories leave Mentions. Notes made from them stay.
    public func disconnect() {
        pollTask?.cancel()
        pollTask = nil
        try? tokens.delete(account: Self.tokenAccount)
        _ = try? repository.removeAll(provider: .azureDevOps, accountId: MentionsFolder.workItemsAccountID)
        organization = nil
        identity = nil
        lastCheckAt = nil
        preferences.save(organization: nil, identity: nil)
        preferences.saveCheckedAt(nil)
        status = .notConnected
        onChecked?(nil)
    }

    // MARK: Checking

    /// Checks now and then every `pollInterval`, while connected.
    public func start() {
        guard isConnected, pollTask == nil else { return }
        let interval = pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await self?.refresh()
            }
        }
        refreshIfStale(minimumInterval: 0)
    }

    public func refreshIfStale(minimumInterval: TimeInterval = 120) {
        guard isConnected, status != .syncing else { return }
        if let lastCheckAt, now().timeIntervalSince(lastCheckAt) < minimumInterval { return }
        Task { await refresh() }
    }

    public func refresh() async {
        guard let organization, let identity, status != .syncing, status != .connecting else { return }
        guard let token = try? tokens.load(account: Self.tokenAccount)?.accessToken else {
            status = .failed("The token isn't in the Keychain any more. Connect again.")
            return
        }
        status = .syncing
        do {
            let fetched = try await AzureDevOpsClient(organization: organization, token: token, transport: transport)
                .workItems(for: identity)
            let checkedAt = now()
            try repository.upsert(fetched.map(\.draft), syncedAt: checkedAt)
            // Closed, reassigned or no longer mentioning you: gone from the list.
            let current = Set(fetched.map(\.draft.key))
            let stale = try repository.items(provider: .azureDevOps, accountId: MentionsFolder.workItemsAccountID, includeDismissed: true)
                .map(\.dedupeKey).filter { !current.contains($0) }
            try repository.remove(keys: stale)
            lastCheckAt = checkedAt
            preferences.saveCheckedAt(checkedAt)
            status = .ready
            details = Dictionary(fetched.map { ($0.draft.key.externalId, $0) }, uniquingKeysWith: { a, _ in a })
            onChecked?(checkedAt)
        } catch AzureDevOpsError.offline {
            status = .offline
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// The description and acceptance criteria from the last check, if it saw this work item.
    func details(for externalID: String) -> FetchedWorkItem? { details[externalID] }

    // MARK: The note

    /// The note a work item becomes: what it is, a link back, why it concerns
    /// you, its description, and its acceptance criteria as a checklist.
    static func note(for item: FetchedWorkItem?, external: ExternalItem, rank: String, now: Date) -> Note {
        let info = external.workItem
        var specs: [(BlockType, RichText)] = []
        if let info {
            let facts = [info.type + " #\(info.id)", info.state, info.iteration, info.priority.map { "Priority \($0)" }]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            specs.append((.paragraph, RichText(plain: facts)))
        }
        if let url = external.webUrl {
            specs.append((.paragraph, RichText(runs: [TextRun("Open in Azure DevOps", link: url)])))
        }
        let description = item?.description ?? ""
        if info?.isMentioned == true, !external.preview.isEmpty, external.preview != description {
            specs.append((.paragraph, RichText(plain: info?.mentionedBy.map { "\($0) mentioned you:" } ?? "You were mentioned:")))
            specs.append((.quote, RichText(plain: external.preview)))
        }
        let descriptionLines = lines(description.isEmpty && info?.isMentioned != true ? external.preview : description)
        if !descriptionLines.isEmpty {
            specs.append((.heading3, RichText(plain: "Description")))
            specs += descriptionLines.map { (.paragraph, RichText(plain: $0)) }
        }
        let criteria = lines(item?.acceptanceCriteria ?? "")
        if !criteria.isEmpty {
            specs.append((.heading3, RichText(plain: "Acceptance criteria")))
            specs += criteria.map { (.checklistItem, RichText(plain: $0)) }
        }
        specs.append((.heading3, RichText(plain: "To do")))
        specs.append((.checklistItem, .empty))
        let ranks = Rank.evenlySpaced(specs.count)
        return Note(
            title: info.map { "#\($0.id) " + external.subject } ?? external.subject,
            createdAt: now, manualRank: rank, sourceExternalItemId: external.id,
            blocks: zip(specs, ranks).map { NoteBlock(type: $0.0, rank: $1, content: $0.1) }
        )
    }

    private static func lines(_ text: String) -> [String] {
        let all: [String] = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return Array(all.prefix(60))
    }
}

/// Azure DevOps settings in UserDefaults. The token itself is in the Keychain.
public final class AzureDevOpsPreferences: @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func organization() -> AzureDevOpsOrganization? { decode("Plico.AzureDevOps.Organization") }
    func identity() -> AzureDevOpsIdentity? { decode("Plico.AzureDevOps.Identity") }
    func save(organization: AzureDevOpsOrganization?, identity: AzureDevOpsIdentity?) {
        encode(organization, "Plico.AzureDevOps.Organization")
        encode(identity, "Plico.AzureDevOps.Identity")
    }
    func checkedAt() -> Date? { defaults.object(forKey: "Plico.AzureDevOps.CheckedAt") as? Date }
    func saveCheckedAt(_ value: Date?) { defaults.set(value, forKey: "Plico.AzureDevOps.CheckedAt") }
    /// Notes were once made by themselves; these said which and whether. Not used any more.
    func forgetAutomaticNotes() {
        defaults.removeObject(forKey: "Plico.AzureDevOps.CreatesNotes")
        defaults.removeObject(forKey: "Plico.AzureDevOps.NotedItems")
    }

    private func decode<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func encode<T: Encodable>(_ value: T?, _ key: String) {
        if let value, let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}
