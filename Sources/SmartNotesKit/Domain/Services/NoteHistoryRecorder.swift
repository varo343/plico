import Foundation

/// Keeps a note's version history: a version for each stretch of editing by
/// one person, the newest `maxVersions` of them.
///
/// Saves come every few hundred milliseconds while typing; they're gathered
/// for `delay` before a version is written. Changes by the same person within
/// `sessionLength` of the version's start (with no pause longer than
/// `pauseLength`) rewrite that version instead of adding one. Changes from
/// someone else (a shared note) always start a new version.
@MainActor
public final class NoteHistoryRecorder {
    public static let maxVersions = 50
    public static let sessionLength: TimeInterval = 10 * 60
    public static let pauseLength: TimeInterval = 3 * 60

    private let repository: NoteHistoryRepository
    private let now: () -> Date
    private let delay: Duration
    private var pending: [UUID: (note: Note, author: NoteAuthor, savedAt: Date)] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    /// The version being written to, per note: started this run of the app.
    private var sessions: [UUID: Session] = [:]
    /// The note as it was opened, kept as its first version if it has none.
    private var openedAs: [UUID: Note] = [:]

    private struct Session {
        var versionID: UUID
        var author: NoteAuthor
        var startedAt: Date
        var lastChangeAt: Date
        var document: NoteDocument
    }

    public init(repository: NoteHistoryRepository, delay: Duration = .seconds(2), now: @escaping () -> Date = Date.init) {
        self.repository = repository
        self.delay = delay
        self.now = now
    }

    /// The note is open in the editor: if it gets changed and has no history
    /// yet, how it was before becomes its first version.
    public func noteOpened(_ note: Note) {
        openedAs[note.id] = note
    }

    /// The note was saved by `author`; the version is written shortly after.
    public func noteSaved(_ note: Note, by author: NoteAuthor) {
        pending[note.id] = (note, author, now())
        tasks[note.id]?.cancel()
        let delay = delay
        tasks[note.id] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.write(note.id)
        }
    }

    /// Someone else's changes arrived (a shared note): always a version of its own.
    public func record(_ note: Note, by author: NoteAuthor, at date: Date) {
        let document = NoteDocument(note)
        if let waiting = pending[note.id], NoteDocument(waiting.note) == document {
            // That save was these changes landing here: they're theirs, not this person's.
            tasks[note.id]?.cancel()
            tasks[note.id] = nil
            pending[note.id] = nil
        }
        write(note.id)
        if let current = sessions[note.id], current.document == document { return }
        do {
            let id = try recordVersion(of: note, document: document, by: author, at: date, replacing: nil)
            // The next change made here starts its own version.
            sessions[note.id] = Session(versionID: id, author: author, startedAt: .distantPast, lastChangeAt: date, document: document)
        } catch {
            Log.persistence.error("Saving a version failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Writes the pending versions now (switching notes, quitting).
    public func flush() {
        for id in Array(pending.keys) { write(id) }
    }

    /// The note was restored or deleted for good: forget what was gathered.
    public func forget(_ noteID: UUID) {
        tasks[noteID]?.cancel()
        tasks[noteID] = nil
        pending[noteID] = nil
        sessions[noteID] = nil
        openedAs[noteID] = nil
    }

    // MARK: Private

    private func write(_ noteID: UUID) {
        tasks[noteID]?.cancel()
        tasks[noteID] = nil
        // Dated when it was saved, not when it's written.
        guard let (note, author, date) = pending.removeValue(forKey: noteID) else { return }
        let document = NoteDocument(note)
        do {
            var session = sessions[noteID]
            if session == nil, let latest = try repository.versions(of: noteID).first {
                // Started before this run: not added to, but changes matching it add nothing.
                session = Session(versionID: latest.id, author: latest.author, startedAt: .distantPast,
                                  lastChangeAt: latest.createdAt, document: try repository.document(ofVersion: latest.id) ?? document)
            } else if session == nil, let original = openedAs[noteID], NoteDocument(original) != document {
                let id = try recordVersion(of: original, document: NoteDocument(original), by: author, at: original.updatedAt, replacing: nil)
                session = Session(versionID: id, author: author, startedAt: .distantPast, lastChangeAt: original.updatedAt,
                                  document: NoteDocument(original))
            }
            if let current = session, current.document == document { return }
            if let current = session, current.author.isSamePerson(as: author),
               date.timeIntervalSince(current.startedAt) < Self.sessionLength,
               date.timeIntervalSince(current.lastChangeAt) < Self.pauseLength {
                try recordVersion(of: note, document: document, by: author, at: date, replacing: current.versionID)
                sessions[noteID] = Session(versionID: current.versionID, author: author, startedAt: current.startedAt,
                                           lastChangeAt: date, document: document)
            } else {
                let id = try recordVersion(of: note, document: document, by: author, at: date, replacing: nil)
                sessions[noteID] = Session(versionID: id, author: author, startedAt: date, lastChangeAt: date, document: document)
            }
        } catch {
            Log.persistence.error("Saving a version failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    @discardableResult
    private func recordVersion(of note: Note, document: NoteDocument, by author: NoteAuthor, at date: Date, replacing: UUID?) throws -> UUID {
        let id = try repository.record(noteID: note.id, document: document, images: NoteDocument.images(in: note.blocks),
                                       author: author, at: date, replacing: replacing)
        if replacing == nil { try repository.prune(noteID: note.id, keeping: Self.maxVersions) }
        return id
    }
}
