import Foundation
import SwiftData

/// Composition root: owns the model container and hands out repositories.
@MainActor
public final class AppDependencies {
    public let modelContainer: ModelContainer
    public let notes: NoteRepository
    public let externalItems: ExternalItemRepository
    public let integrationStates: IntegrationStateRepository
    public let settings: SettingsStore
    public let outlookSession: OutlookSession
    public let outlookPreferences: OutlookPreferences
    /// Each note's version history.
    public let history: NoteHistoryRepository
    /// Which notes are shared on Plico Cloud, and what the server last had.
    public let sharedNotes: SharedNoteLinkRepository
    public let cloudPreferences: CloudPreferences
    /// Plico Cloud's session (the Keychain; in memory for tests and demos).
    public let cloudTokens: TokenStore
    /// How Plico Cloud is reached (tests talk to a fake server).
    public var cloudTransport: HTTPTransport = URLSessionTransport()
    public var cloudSocket: (URL) -> RealtimeSocket = { URLSessionRealtimeSocket(url: $0) }
    /// How soon a shared note's changes go out, and how often Plico checks for others'.
    public var cloudPushDelay: Duration = .seconds(1)
    public var cloudPollInterval: Duration = .seconds(60)
    public let azureDevOpsPreferences: AzureDevOpsPreferences
    /// The Azure DevOps personal access token (the Keychain; in memory for tests and demos).
    public let azureDevOpsTokens: TokenStore
    public var azureDevOpsTransport: HTTPTransport = URLSessionTransport()
    public var azureDevOpsPollInterval: Duration = .seconds(600)
    public let isInMemory: Bool
    /// Reads the titles of pasted links. Only the real store goes online for
    /// them: tests and demos stay offline.
    public var linkTitles: (any LinkTitleFetching)?

    public init(modelContainer: ModelContainer, settings: SettingsStore, isInMemory: Bool,
                outlookSession: OutlookSession? = nil, outlookPreferences: OutlookPreferences = OutlookPreferences(),
                cloudPreferences: CloudPreferences = CloudPreferences(), cloudTokens: TokenStore? = nil,
                azureDevOpsPreferences: AzureDevOpsPreferences = AzureDevOpsPreferences(), azureDevOpsTokens: TokenStore? = nil) {
        self.modelContainer = modelContainer
        // Saves are explicit (autosave debounce lives in the editor layer).
        modelContainer.mainContext.autosaveEnabled = false
        self.notes = SwiftDataNoteRepository(container: modelContainer)
        self.externalItems = SwiftDataExternalItemRepository(container: modelContainer)
        self.integrationStates = SwiftDataIntegrationStateRepository(container: modelContainer)
        self.history = SwiftDataNoteHistoryRepository(container: modelContainer)
        self.sharedNotes = SwiftDataSharedNoteLinkRepository(container: modelContainer)
        self.cloudPreferences = cloudPreferences
        self.cloudTokens = cloudTokens ?? KeychainTokenStore(service: "local.plico.cloud")
        self.azureDevOpsPreferences = azureDevOpsPreferences
        self.azureDevOpsTokens = azureDevOpsTokens ?? KeychainTokenStore(service: "local.plico.azuredevops")
        self.settings = settings
        self.isInMemory = isInMemory
        self.outlookSession = outlookSession ?? OutlookSession(tokenStore: KeychainTokenStore())
        self.outlookPreferences = outlookPreferences
    }

    /// Permanently removes all local data: notes (including Trash), cached
    /// Outlook items, sync state and settings. Callers must confirm with the user first.
    public func deleteAllData() throws {
        try notes.deleteAll()
        let context = modelContainer.mainContext
        try context.fetch(FetchDescriptor<ExternalItemRecord>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<IntegrationStateRecord>()).forEach(context.delete)
        try context.save()
        settings.save(.defaults)
    }

    /// The real on-disk store in Application Support.
    public static func live() throws -> AppDependencies {
        let url = try PersistenceController.defaultStoreURL()
        let container = try PersistenceController.makeContainer(.onDisk(url))
        let dependencies = AppDependencies(modelContainer: container, settings: UserDefaultsSettingsStore(), isInMemory: false)
        dependencies.linkTitles = WebLinkTitleFetcher()
        return dependencies
    }

    /// Throwaway store for tests, previews and demos. Settings are isolated too.
    public static func inMemory(seedSampleData: Bool = false, now: Date = .now) throws -> AppDependencies {
        let container = try PersistenceController.makeContainer(.inMemory)
        let suite = "SmartNotes.InMemory.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let deps = AppDependencies(
            modelContainer: container,
            settings: UserDefaultsSettingsStore(defaults: defaults),
            isInMemory: true,
            outlookSession: OutlookSession(tokenStore: InMemoryTokenStore()),
            outlookPreferences: OutlookPreferences(defaults: defaults),
            cloudPreferences: CloudPreferences(defaults: defaults),
            cloudTokens: InMemoryTokenStore(),
            azureDevOpsPreferences: AzureDevOpsPreferences(defaults: defaults),
            azureDevOpsTokens: InMemoryTokenStore()
        )
        if seedSampleData {
            for note in SampleData.notes(now: now) {
                try deps.notes.save(note)
            }
        }
        return deps
    }

    /// Chooses the store from launch arguments:
    /// `--sample-data` seeds an in-memory store (never touches real notes),
    /// `--in-memory` uses an empty in-memory store,
    /// `--portfolio-demo [--light]` a fictional workspace for screenshots.
    public static func fromLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) throws -> AppDependencies {
        if arguments.contains("--portfolio-demo") {
            return try PortfolioDemo.dependencies(appearance: arguments.contains("--light") ? .light : .dark)
        }
        if arguments.contains("--sample-data") {
            return try inMemory(seedSampleData: true)
        }
        if arguments.contains("--in-memory") {
            return try inMemory()
        }
        return try live()
    }
}
