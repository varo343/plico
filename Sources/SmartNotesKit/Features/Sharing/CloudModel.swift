import AppKit
import Foundation
import Observation

/// Where Plico Cloud's project and account are remembered (not the session:
/// its tokens are in the Keychain).
public final class CloudPreferences: @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func configuration() -> CloudConfiguration? { decode("Plico.Cloud.Configuration") }
    func saveConfiguration(_ value: CloudConfiguration?) { encode(value, "Plico.Cloud.Configuration") }
    func account() -> CloudAccount? { decode("Plico.Cloud.Account") }
    func saveAccount(_ value: CloudAccount?) { encode(value, "Plico.Cloud.Account") }
    /// Shared notes deleted here for good: never brought back by a sync.
    func ignoredNotes() -> Set<UUID> { decode("Plico.Cloud.IgnoredNotes") ?? [] }
    func saveIgnoredNotes(_ value: Set<UUID>) { encode(value, "Plico.Cloud.IgnoredNotes") }

    private func decode<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func encode<T: Encodable>(_ value: T?, _ key: String) {
        if let value, let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

/// Plico Cloud: sharing notes with other people and seeing who's in them.
///
/// A shared note keeps living on this Mac like any other; its copy on the
/// server is kept in step. Saving here sends the new version (a second
/// later); someone else saving tells this Mac over the note's realtime
/// channel, and every minute Plico also checks for notes shared with you and
/// for changes. When two people change the note at once, the changes are
/// merged row by row (`NoteMerge`). Everything is done in order, one step at
/// a time.
@MainActor
@Observable
public final class CloudModel {
    public private(set) var configuration: CloudConfiguration?
    public private(set) var account: CloudAccount?
    /// Signing in or up.
    public private(set) var isAuthenticating = false
    public var authMessage: String?
    public private(set) var syncError: String?
    public private(set) var lastSyncAt: Date?
    /// Notes shared on the account signed in.
    public private(set) var sharedNoteIDs: Set<UUID> = []
    /// Notes this account owns (the others were shared with it).
    public private(set) var ownedNoteIDs: Set<UUID> = []
    /// Who else has each note open.
    public private(set) var presence: [UUID: [Collaborator]] = [:]
    /// The people each note is shared with, once asked for (the share panel).
    public private(set) var members: [UUID: [CloudMember]] = [:]
    /// Notes being sent or fetched right now.
    public private(set) var syncingNoteIDs: Set<UUID> = []
    /// When each collaborator last saved (their avatar glows for a moment).
    public private(set) var lastSavedBy: [String: Date] = [:]

    @ObservationIgnored private let notes: NotesModel
    @ObservationIgnored private let repository: NoteRepository
    @ObservationIgnored private let links: SharedNoteLinkRepository
    @ObservationIgnored private let recorder: NoteHistoryRecorder
    @ObservationIgnored private let preferences: CloudPreferences
    @ObservationIgnored private let tokens: TokenStore
    @ObservationIgnored private let transport: HTTPTransport
    @ObservationIgnored private let makeSocket: (URL) -> RealtimeSocket
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let pushDelay: Duration
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private var client: CloudClient?
    @ObservationIgnored private var realtime: RealtimeConnection?
    @ObservationIgnored private var openNoteID: UUID?
    @ObservationIgnored private var openPage = 0
    @ObservationIgnored private var pushTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored private var downloadedImages: [UUID: NoteImage] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var queuedSteps = 0
    @ObservationIgnored private var finishedSteps = 0

    public init(notes: NotesModel, repository: NoteRepository, links: SharedNoteLinkRepository, recorder: NoteHistoryRecorder,
                preferences: CloudPreferences, tokens: TokenStore, transport: HTTPTransport = URLSessionTransport(),
                makeSocket: @escaping (URL) -> RealtimeSocket = { URLSessionRealtimeSocket(url: $0) },
                pushDelay: Duration = .seconds(1), pollInterval: Duration = .seconds(60), now: @escaping () -> Date = Date.init) {
        self.notes = notes
        self.repository = repository
        self.links = links
        self.recorder = recorder
        self.preferences = preferences
        self.tokens = tokens
        self.transport = transport
        self.makeSocket = makeSocket
        self.pushDelay = pushDelay
        self.pollInterval = pollInterval
        self.now = now
        self.configuration = preferences.configuration()
        if let configuration {
            client = CloudClient(configuration: configuration, transport: transport, tokens: tokens)
            account = preferences.account()
        }
        if account != nil { start() }
    }

    // MARK: State

    public var isConfigured: Bool { configuration != nil }
    public var isSignedIn: Bool { account != nil }

    /// Who's making changes here, for the version history.
    public var author: NoteAuthor {
        account?.author ?? NoteAuthor(name: NSFullUserName().isEmpty ? "You" : NSFullUserName())
    }

    public func isShared(_ noteID: UUID) -> Bool { sharedNoteIDs.contains(noteID) }
    public func isOwner(of noteID: UUID) -> Bool { ownedNoteIDs.contains(noteID) }
    public func collaborators(in noteID: UUID) -> [Collaborator] { presence[noteID] ?? [] }

    /// The display name of an account seen in a shared note.
    public func name(of accountID: String?) -> String? {
        guard let accountID else { return nil }
        if accountID == account?.id { return account?.author.name }
        return names[accountID]
    }

    // MARK: Setup

    /// Connects Plico to a Supabase project. Returns false when the address or key isn't usable.
    @discardableResult
    public func configure(address: String, key: String) -> Bool {
        guard let new = CloudConfiguration(address: address, key: key) else { return false }
        guard new != configuration else { return true }
        if account != nil { signOutNow() }
        configuration = new
        preferences.saveConfiguration(new)
        client = CloudClient(configuration: new, transport: transport, tokens: tokens)
        return true
    }

    public func removeConfiguration() {
        if account != nil { signOutNow() }
        configuration = nil
        client = nil
        preferences.saveConfiguration(nil)
    }

    public func signIn(email: String, password: String) async {
        await authenticate { client in .signedIn(try await client.signIn(email: email, password: password)) }
    }

    public func signUp(email: String, password: String, name: String) async {
        await authenticate { client in try await client.signUp(email: email, password: password, displayName: name) }
    }

    public func signOut() {
        signOutNow()
    }

    public func setDisplayName(_ name: String) async {
        guard var account, let client else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != account.displayName else { return }
        do {
            try await client.setDisplayName(trimmed, accountID: account.id)
            account.displayName = trimmed
            self.account = account
            preferences.saveAccount(account)
            if let openNoteID, isShared(openNoteID) { joinChannel(openNoteID) }
        } catch {
            authMessage = error.localizedDescription
        }
    }

    // MARK: Sharing

    /// Puts the note on Plico Cloud, owned by the account signed in.
    public func share(_ noteID: UUID) async throws {
        guard let client, let account else { throw CloudError.signedOut }
        guard !isShared(noteID) else { return }
        notes.flush()
        guard let note = currentNote(noteID) else { return }
        let document = NoteDocument(note)
        try await run(noteID) {
            for image in NoteDocument.images(in: note.blocks).values { try await client.upload(image, of: noteID) }
            let head: RemoteNoteHead
            do {
                head = try await client.createNote(id: noteID, document: document)
            } catch CloudError.server(let message) where message.localizedCaseInsensitiveContains("duplicate") {
                // Shared before from this account: take up the copy that's there.
                try await self.fetch(noteID)
                return
            }
            try self.links.save(SharedNoteLink(noteID: noteID, ownerID: head.ownerID, accountID: account.id,
                                               remoteVersion: head.version, base: document, uploadedImages: document.imageIDs,
                                               lastSyncedAt: self.now()))
            var ignored = self.preferences.ignoredNotes()
            if ignored.remove(noteID) != nil { self.preferences.saveIgnoredNotes(ignored) }
        }
        refreshLinks()
        if openNoteID == noteID { joinChannel(noteID) }
        // The note may have changed while it was being sent.
        schedulePush(noteID)
    }

    /// Shares the note (first, if it isn't yet) with the person at `email`.
    public func invite(_ email: String, to noteID: UUID) async throws -> InviteOutcome {
        guard let client else { throw CloudError.signedOut }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !isShared(noteID) { try await share(noteID) }
        let outcome = try await client.invite(email: email, to: noteID)
        await loadMembers(of: noteID)
        return outcome
    }

    public func loadMembers(of noteID: UUID) async {
        guard let client, let link = try? links.link(for: noteID) else { return }
        do {
            let people = try await client.members(of: noteID, ownerID: link.ownerID)
            members[noteID] = people
            for person in people { if let id = person.userID { names[id] = person.name } }
        } catch CloudError.signedOut {
            sessionEnded()
        } catch {
            syncError = error.localizedDescription
        }
    }

    public func remove(_ member: CloudMember, from noteID: UUID) async throws {
        guard let client else { throw CloudError.signedOut }
        try await client.remove(userID: member.userID, email: member.kind == .invited ? member.email : nil, from: noteID)
        await loadMembers(of: noteID)
    }

    /// The owner stops sharing: the copy on the server goes, everyone keeps their own.
    public func stopSharing(_ noteID: UUID) async throws {
        guard let client else { throw CloudError.signedOut }
        try await client.deleteNote(id: noteID)
        unlink(noteID)
    }

    /// Someone it was shared with leaves the note; their copy stays theirs.
    public func leave(_ noteID: UUID) async throws {
        guard let client else { throw CloudError.signedOut }
        try await client.remove(from: noteID)
        unlink(noteID)
    }

    /// Checks for new shared notes and changes now.
    public func syncNow() {
        enqueue { await self.pull() }
    }

    // MARK: Events from the app

    /// The note open in the editor changed.
    public func noteOpened(_ noteID: UUID?) {
        guard noteID != openNoteID else { return }
        if let openNoteID { realtime?.leave(openNoteID) }
        openNoteID = noteID
        openPage = 0
        guard let noteID, isShared(noteID) else { return }
        joinChannel(noteID)
        enqueue { try? await self.fetchIfNewer(noteID) }
    }

    /// The open note shows another page (the others see which).
    public func pageShown(_ page: Int) {
        guard page != openPage else { return }
        openPage = page
        if let openNoteID, isShared(openNoteID) { joinChannel(openNoteID) }
    }

    /// The note was saved here: its new version goes out shortly.
    public func noteSaved(_ note: Note) {
        guard isShared(note.id) else { return }
        schedulePush(note.id)
    }

    /// These notes are being deleted for good: the owner's stop being shared,
    /// the others are left. They aren't brought back by the next sync.
    public func willDeletePermanently(_ noteIDs: [UUID]) {
        let shared = noteIDs.filter(isShared)
        guard !shared.isEmpty else { return }
        preferences.saveIgnoredNotes(preferences.ignoredNotes().union(shared))
        let owned = shared.filter(isOwner)
        for id in shared { unlink(id) }
        guard let client else { return }
        enqueue {
            for id in shared {
                if owned.contains(id) { try? await client.deleteNote(id: id) } else { try? await client.remove(from: id) }
            }
        }
    }

    // MARK: Sync

    private func start() {
        guard let configuration, let account, let client else { return }
        refreshLinks()
        let connection = RealtimeConnection(configuration: configuration, myID: account.id,
                                            accessToken: { try await client.accessToken() }, makeSocket: makeSocket)
        connection.onPresence = { [weak self] noteID, people in
            guard let self else { return }
            if people.isEmpty { self.presence[noteID] = nil } else { self.presence[noteID] = people }
            for person in people { self.names[person.id] = person.name }
        }
        connection.onMessage = { [weak self] noteID, event, payload in
            guard let self, event == "saved" else { return }
            if let by = payload["by"] as? String { self.lastSavedBy[by] = self.now() }
            self.enqueue { try? await self.fetchIfNewer(noteID) }
        }
        realtime = connection
        if let openNoteID, isShared(openNoteID) { joinChannel(openNoteID) }
        enqueue { await self.pull() }
        let interval = pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                self?.enqueue { await self?.pull() }
            }
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncNow() }
        })
    }

    private func stop() {
        pollTask?.cancel()
        pollTask = nil
        pushTasks.values.forEach { $0.cancel() }
        pushTasks = [:]
        realtime?.close()
        realtime = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        presence = [:]
        members = [:]
    }

    /// Runs sync steps one after another, so two never work on a note at once.
    private func enqueue(_ step: @escaping @MainActor () async -> Void) {
        let previous = queue
        queuedSteps += 1
        queue = Task { @MainActor in
            await previous?.value
            await step()
            self.finishedSteps += 1
        }
    }

    /// Waits until every sync step asked for so far has run (tests).
    func settle() async {
        for _ in 0..<1_000 {
            if pushTasks.isEmpty, finishedSteps == queuedSteps { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Waits for the steps queued so far, then runs `step` (for actions the user waits on).
    private func run(_ noteID: UUID, _ step: @escaping @MainActor () async throws -> Void) async throws {
        let previous = queue
        let task = Task { @MainActor () throws -> Void in
            await previous?.value
            self.syncingNoteIDs.insert(noteID)
            defer { self.syncingNoteIDs.remove(noteID) }
            try await step()
        }
        queuedSteps += 1
        queue = Task { @MainActor in
            _ = try? await task.value
            self.finishedSteps += 1
        }
        do {
            try await task.value
        } catch CloudError.signedOut {
            sessionEnded()
            throw CloudError.signedOut
        }
    }

    private func schedulePush(_ noteID: UUID) {
        pushTasks[noteID]?.cancel()
        let delay = pushDelay
        pushTasks[noteID] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.pushTasks[noteID] = nil
            self?.enqueue { await self?.push(noteID) }
        }
    }

    private func push(_ noteID: UUID, attempt: Int = 0) async {
        guard let client, let account, var link = try? links.link(for: noteID), link.accountID == account.id,
              let note = currentNote(noteID) else { return }
        let document = NoteDocument(note)
        guard document != link.base else { return }
        syncingNoteIDs.insert(noteID)
        defer { syncingNoteIDs.remove(noteID) }
        do {
            let images = NoteDocument.images(in: note.blocks)
            for id in document.imageIDs.subtracting(link.uploadedImages) {
                guard let image = images[id] else { continue }
                try await client.upload(image, of: noteID)
                link.uploadedImages.insert(id)
            }
            let version = try await client.saveNote(id: noteID, document: document, baseVersion: link.remoteVersion)
            link.remoteVersion = version
            link.base = document
            link.lastSyncedAt = now()
            try links.save(link)
            realtime?.broadcast(noteID, event: "saved", payload: ["version": version, "by": account.id])
            lastSyncAt = now()
            syncError = nil
            // Typed while it was being sent: send that too.
            if let latest = currentNote(noteID), NoteDocument(latest) != document { schedulePush(noteID) }
        } catch CloudError.conflict where attempt < 3 {
            // Someone saved first: take their version in, then send the merge.
            do {
                try await fetch(noteID)
                await push(noteID, attempt: attempt + 1)
            } catch {
                syncError = error.localizedDescription
            }
        } catch CloudError.signedOut {
            sessionEnded()
        } catch CloudError.forbidden, CloudError.notFound {
            unlink(noteID)
        } catch {
            syncError = error.localizedDescription
        }
    }

    private func pull() async {
        guard let client, let account else { return }
        do {
            let heads = try await client.noteHeads()
            let linked = Dictionary(uniqueKeysWithValues: try links.allLinks().filter { $0.accountID == account.id }.map { ($0.noteID, $0) })
            let ignored = preferences.ignoredNotes()
            await learnNames(heads.compactMap(\.updatedBy) + heads.map(\.ownerID))
            for head in heads where !ignored.contains(head.id) {
                if let link = linked[head.id], link.remoteVersion >= head.version { continue }
                try await fetch(head.id)
            }
            // No longer shared with this account (or the owner stopped sharing it).
            let present = Set(heads.map(\.id))
            for id in linked.keys where !present.contains(id) { unlink(id) }
            refreshLinks()
            lastSyncAt = now()
            syncError = nil
        } catch CloudError.signedOut {
            sessionEnded()
        } catch {
            syncError = error.localizedDescription
        }
    }

    private func fetchIfNewer(_ noteID: UUID) async throws {
        guard let client else { return }
        let remote = try await client.note(id: noteID)
        if let link = try links.link(for: noteID), link.remoteVersion >= remote.head.version { return }
        try await apply(remote)
    }

    private func fetch(_ noteID: UUID) async throws {
        guard let client else { return }
        try await apply(try await client.note(id: noteID))
    }

    /// Brings a version from the server into the note here, merged with the
    /// changes made here since the last one.
    private func apply(_ remote: RemoteNote) async throws {
        guard let client, let account else { return }
        let noteID = remote.head.id
        syncingNoteIDs.insert(noteID)
        defer { syncingNoteIDs.remove(noteID) }
        if let updatedBy = remote.head.updatedBy, names[updatedBy] == nil { await learnNames([updatedBy]) }
        // The pictures this Mac hasn't got.
        let local = currentNote(noteID)
        let known = local.map { NoteDocument.images(in: $0.blocks) } ?? [:]
        for id in remote.document.imageIDs where known[id] == nil && downloadedImages[id] == nil {
            if let data = try? await client.downloadImage(id, of: noteID), let image = NoteImage(data: data, id: id) {
                downloadedImages[id] = image
            }
        }

        let link = try links.link(for: noteID).flatMap { $0.accountID == account.id ? $0 : nil }
        let author = NoteAuthor(id: remote.head.updatedBy, name: name(of: remote.head.updatedBy) ?? "Someone")
        // What was typed here before goes into the history as this person's.
        recorder.flush()
        var merged = remote.document
        if currentNote(noteID) != nil {
            notes.applyChanges(to: noteID, at: remote.head.updatedAt) { local in
                let mine = NoteDocument(local)
                // Never shared from here before: the server's copy is the one to keep.
                merged = NoteMerge.merge(base: link?.base ?? mine, local: mine, remote: remote.document)
                let images = NoteDocument.images(in: local.blocks).merging(self.downloadedImages) { mine, _ in mine }
                return (merged.title, merged.noteBlocks { images[$0] })
            }
        } else {
            let note = Note(id: noteID, title: remote.document.title, createdAt: remote.head.createdAt,
                            updatedAt: remote.head.updatedAt, manualRank: "",
                            blocks: remote.document.noteBlocks { self.downloadedImages[$0] })
            notes.addSharedNote(note)
        }
        try links.save(SharedNoteLink(noteID: noteID, ownerID: remote.head.ownerID, accountID: account.id,
                                      remoteVersion: remote.head.version, base: remote.document,
                                      uploadedImages: (link?.uploadedImages ?? []).union(remote.document.imageIDs),
                                      lastSyncedAt: now()))
        if let note = currentNote(noteID), remote.head.updatedBy != account.id || link == nil {
            recorder.record(note, by: author, at: remote.head.updatedAt)
        }
        refreshLinks()
        if merged != remote.document { schedulePush(noteID) }
        if openNoteID == noteID, realtime?.joinedNotes.contains(noteID) != true { joinChannel(noteID) }
    }

    // MARK: Helpers

    private func authenticate(_ action: (CloudClient) async throws -> SignUpOutcome) async {
        guard let client else {
            authMessage = CloudError.notConfigured.localizedDescription
            return
        }
        isAuthenticating = true
        authMessage = nil
        defer { isAuthenticating = false }
        do {
            switch try await action(client) {
            case .signedIn(let account):
                self.account = account
                preferences.saveAccount(account)
                start()
            case .confirmEmail:
                authMessage = "Check your email to confirm your account, then sign in."
            }
        } catch {
            authMessage = error.localizedDescription
        }
    }

    private func signOutNow() {
        stop()
        let client = client
        Task { await client?.signOut() }
        account = nil
        preferences.saveAccount(nil)
        sharedNoteIDs = []
        ownedNoteIDs = []
        syncError = nil
    }

    private func sessionEnded() {
        guard account != nil else { return }
        signOutNow()
        authMessage = "Your Plico Cloud session ended. Sign in again to keep your shared notes in step."
    }

    private func unlink(_ noteID: UUID) {
        try? links.deleteLink(for: noteID)
        realtime?.leave(noteID)
        members[noteID] = nil
        presence[noteID] = nil
        refreshLinks()
    }

    private func refreshLinks() {
        guard let account else { return }
        let mine = (try? links.allLinks())?.filter { $0.accountID == account.id } ?? []
        let shared = Set(mine.map(\.noteID)), owned = Set(mine.filter { $0.ownerID == account.id }.map(\.noteID))
        if shared != sharedNoteIDs { sharedNoteIDs = shared }
        if owned != ownedNoteIDs { ownedNoteIDs = owned }
    }

    private func joinChannel(_ noteID: UUID) {
        guard let account else { return }
        realtime?.join(noteID, name: account.author.name, email: account.email, page: openPage)
    }

    private func learnNames(_ ids: [String]) async {
        let unknown = Set(ids).subtracting(names.keys).subtracting([account?.id ?? ""])
        guard let client, !unknown.isEmpty, let profiles = try? await client.profiles(Array(unknown)) else { return }
        for profile in profiles { names[profile.id] = profile.name }
    }

    /// The note with every page: the editor's copy when it's open.
    private func currentNote(_ noteID: UUID) -> Note? {
        if let editor = notes.editor, editor.note.id == noteID { return editor.fullNote }
        return try? repository.note(id: noteID)
    }
}
