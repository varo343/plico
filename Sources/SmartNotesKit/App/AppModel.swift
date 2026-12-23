import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// Top-level app state: the selected destination and feature models.
@MainActor
@Observable
public final class AppModel {
    public let dependencies: AppDependencies
    public let notes: NotesModel
    public let settings: SettingsModel
    public let outlook: OutlookModel
    /// Writes each note's version history.
    public let history: NoteHistoryRecorder
    public let cloud: CloudModel
    /// Azure DevOps: your User Stories in Mentions, and as notes.
    public let workItems: WorkItemsModel
    /// The open note's history or info, shown over the note.
    public var noteSheet: NoteSheet?

    public var destination: SidebarDestination = .notes {
        didSet { if destination != oldValue { notes.flush() } }
    }
    /// Settings open in a sheet over the window, at this pane.
    public var isSettingsOpen = false
    public var settingsPane: SettingsPane = .general
    /// Under Integrations: the service whose page is open (nil: the list).
    public var openIntegration: Integration?
    /// The list column can be hidden to give the note the whole window.
    public var isListVisible = true

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    public init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        self.notes = NotesModel(repository: dependencies.notes, settings: dependencies.settings)
        notes.linkTitles = dependencies.linkTitles
        self.settings = SettingsModel(store: dependencies.settings)
        self.outlook = OutlookModel(
            repository: dependencies.externalItems,
            integrationStates: dependencies.integrationStates,
            session: dependencies.outlookSession,
            preferences: dependencies.outlookPreferences,
            mentionsFolder: dependencies.isInMemory ? nil : try? MentionsFolder.defaultURL()
        )
        self.history = NoteHistoryRecorder(repository: dependencies.history)
        self.cloud = CloudModel(notes: notes, repository: dependencies.notes, links: dependencies.sharedNotes,
                                recorder: history, preferences: dependencies.cloudPreferences, tokens: dependencies.cloudTokens,
                                transport: dependencies.cloudTransport, makeSocket: dependencies.cloudSocket,
                                pushDelay: dependencies.cloudPushDelay, pollInterval: dependencies.cloudPollInterval)
        self.workItems = WorkItemsModel(repository: dependencies.externalItems, preferences: dependencies.azureDevOpsPreferences,
                                        tokens: dependencies.azureDevOpsTokens, transport: dependencies.azureDevOpsTransport,
                                        pollInterval: dependencies.azureDevOpsPollInterval)
        let history = history, cloud = cloud
        notes.onNoteSaved = { note in
            history.noteSaved(note, by: cloud.author)
            cloud.noteSaved(note)
        }
        notes.onNoteOpened = { note in
            history.flush()
            if let note { history.noteOpened(note) }
            cloud.noteOpened(note?.id)
        }
        notes.onWillDeletePermanently = { ids in
            ids.forEach(history.forget)
            cloud.willDeletePermanently(ids)
        }
        notes.load()
        let outlook = outlook
        workItems.onChecked = { outlook.workItemsUpdated(checkedAt: $0) }
        // Writing first: the caret starts in the open note, not in Search.
        notes.editor?.focusFirstBlock(scrollsIntoView: false)
    }

    /// Explicit "Create Note" on an email or a User Story: a new editable note
    /// with a link back. If it already has one, that note opens instead.
    public func createNote(fromMention item: ExternalItem) {
        if let existing = noteID(forMention: item) {
            destination = .notes
            notes.select(existing)
            return
        }
        let rank = ManualOrdering.rankForNewNote(existing: notes.activeNotes)
        let note = item.workItem != nil
            ? WorkItemsModel.note(for: workItems.details(for: item.externalId), external: item, rank: rank, now: .now)
            : outlook.makeNote(from: item, rank: rank)
        destination = .notes
        notes.addNote(note)
    }

    /// The note made from this email or User Story that is still in your notes (not in the Trash).
    public func noteID(forMention item: ExternalItem) -> UUID? {
        ((try? dependencies.notes.allNotes()) ?? []).first { !$0.isTrashed && $0.sourceExternalItemId == item.id }?.id
    }

    /// Opens Settings at a pane, or straight at an integration's page.
    public func openSettings(_ pane: SettingsPane? = nil, integration: Integration? = nil) {
        if let integration {
            settingsPane = .integrations
            openIntegration = integration
        } else if let pane {
            settingsPane = pane
            openIntegration = nil
        }
        isSettingsOpen = true
    }

    /// FAB and ⌘N behave identically from any destination.
    public func createNote() {
        destination = .notes
        notes.createNote()
    }

    // MARK: Note sheets

    public func showHistory() {
        guard let editor = notes.editor else { return }
        notes.flush()
        history.flush()
        noteSheet = .history(editor.note.id)
    }

    public func showInfo() {
        guard let editor = notes.editor else { return }
        notes.flush()
        history.flush()
        noteSheet = .info(editor.note.id)
    }

    // MARK: Markdown files

    /// Opened from Finder, dropped on the list or picked in the open panel:
    /// each file becomes a note.
    public func openMarkdownFiles(_ urls: [URL]) {
        destination = .notes
        notes.importMarkdownFiles(urls)
    }

    /// File ▸ Open Markdown…
    public func chooseMarkdownFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ["net.daringfireball.markdown", "public.markdown"].compactMap { UTType($0) }
            + MarkdownDocument.fileExtensions.compactMap { UTType(filenameExtension: $0) } + [.plainText]
        panel.prompt = "Open"
        panel.message = "Each Markdown file becomes a note. The files themselves aren't changed."
        guard panel.runModal() == .OK else { return }
        openMarkdownFiles(panel.urls)
    }

    // MARK: Data

    /// Asks for a destination folder and writes a full export there.
    public func exportAllNotes() {
        notes.flush()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose where to save the Plico export."
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        do {
            let result = try DataExporter.export(try dependencies.notes.allNotes(), into: parent)
            let alert = NSAlert()
            alert.messageText = "Exported \(result.noteCount) notes"
            alert.informativeText = result.folder.path
            alert.addButton(withTitle: "Show in Finder")
            alert.addButton(withTitle: "OK")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([result.folder])
            }
        } catch {
            showError("Export failed", error)
        }
    }

    public func revealStoreInFinder() {
        guard let url = try? PersistenceController.defaultStoreURL() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Permanently deletes everything. The UI confirms before calling this.
    public func deleteAllData() {
        notes.select(nil)
        outlook.disconnect(removeSavedMessages: true)
        workItems.disconnect()
        // Shared notes would come straight back from the server.
        cloud.signOut()
        do {
            try dependencies.deleteAllData()
        } catch {
            showError("Couldn't delete all data", error)
        }
        settings.reload()
        notes.sortMode = settings.settings.sortMode
        notes.reload()
    }

    private func showError(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    /// Flushes pending edits whenever the app may stop running or lose focus,
    /// and keeps Today's date current.
    public func startLifecycleObservers() {
        guard observers.isEmpty else { return }
        settings.applyAppearance()
        let center = NotificationCenter.default
        for name in [NSApplication.willResignActiveNotification, NSApplication.willTerminateNotification, NSWindow.willCloseNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.notes.flush()
                    self?.history.flush()
                }
            })
        }
        // Date badges ("Today", "Overdue") follow the local calendar: midnight, timezone changes.
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.notes.reload() }
            })
        }
        // Outlook refreshes on launch and when the app comes back to the front (no background push).
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.outlook.refreshIfStale() }
        })
        outlook.refreshIfStale(minimumInterval: 0)
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.workItems.refreshIfStale() }
        })
        workItems.start()
        MarkdownOpenQueue.shared.setHandler { [weak self] urls in self?.openMarkdownFiles(urls) }
    }
}

/// A sheet over the open note.
public enum NoteSheet: Identifiable, Hashable {
    case history(UUID)
    case info(UUID)

    public var id: String {
        switch self {
        case .history(let id): "history-\(id)"
        case .info(let id): "info-\(id)"
        }
    }
}
