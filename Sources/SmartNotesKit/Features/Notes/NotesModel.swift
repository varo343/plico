import Foundation
import Observation

/// State and commands for the Notes and Trash destinations: list, search,
/// sorting, selection, and the active editor session.
@MainActor
@Observable
public final class NotesModel {
    public private(set) var groups = NoteSorter.Groups(pinned: [], others: [])
    public private(set) var trashed: [NoteSummary] = []
    public private(set) var selectedNoteID: UUID?
    public private(set) var editor: NoteEditorModel?
    /// Most recently trashed note, offered for Undo.
    public private(set) var recentlyTrashed: NoteSummary?
    /// Every note that the Undo would bring back (more than one when several were ticked).
    public private(set) var recentlyTrashedIDs: [UUID] = []
    /// Notes ticked in the list, to act on several at once.
    public private(set) var checkedNoteIDs: Set<UUID> = []
    /// Some notes are ticked: clicking a row ticks it instead of opening it.
    public var isChoosingNotes: Bool { !checkedNoteIDs.isEmpty }
    /// User-facing message for a failed list operation.
    public var errorMessage: String?
    /// Incremented to ask the list to focus its search field (⌘F).
    public private(set) var searchFocusRequest = 0

    public var searchQuery = "" {
        didSet { if searchQuery != oldValue { reload() } }
    }

    public var sortMode: NoteSortMode {
        didSet {
            guard sortMode != oldValue else { return }
            var settings = settingsStore.load()
            settings.sortMode = sortMode
            settingsStore.save(settings)
            regroup()
        }
    }

    /// Checking a row in a note moves it below the open rows of its list.
    public var movesCheckedRowsDown: Bool {
        didSet {
            guard movesCheckedRowsDown != oldValue else { return }
            var settings = settingsStore.load()
            settings.movesCheckedRowsDown = movesCheckedRowsDown
            settingsStore.save(settings)
            editor?.movesCheckedRowsDown = movesCheckedRowsDown
            editor?.linkTitles = linkTitles
        }
    }

    /// Notes can be dragged whenever the full list is shown. Outside Manual sort,
    /// the first drag switches to Manual, starting from the order on screen.
    public var canReorder: Bool { !isSearching }
    public var isSearching: Bool { !searchQuery.trimmingCharacters(in: .whitespaces).isEmpty }
    public var hasAnyNotes: Bool { !activeNotes.isEmpty }

    /// Names pasted links after their page (nil in tests and in-memory stores).
    @ObservationIgnored public var linkTitles: (any LinkTitleFetching)?
    /// The open note was saved: its whole content (every page), for its
    /// history and its shared copy.
    @ObservationIgnored public var onNoteSaved: (Note) -> Void = { _ in }
    /// A note was opened in the editor (nil: none is).
    @ObservationIgnored public var onNoteOpened: (Note?) -> Void = { _ in }
    /// These notes are about to be deleted for good.
    @ObservationIgnored public var onWillDeletePermanently: ([UUID]) -> Void = { _ in }
    @ObservationIgnored private let repository: NoteRepository
    @ObservationIgnored private let settingsStore: SettingsStore
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let autosaveDelay: Duration
    /// All active (non-trashed) notes, unfiltered by search. Drives Today.
    public private(set) var activeNotes: [NoteSummary] = []
    /// Search hits (or all notes when not searching).
    @ObservationIgnored private var visibleNotes: [NoteSummary] = []

    public init(
        repository: NoteRepository,
        settings: SettingsStore,
        autosaveDelay: Duration = .milliseconds(400),
        now: @escaping () -> Date = Date.init
    ) {
        self.repository = repository
        self.settingsStore = settings
        self.autosaveDelay = autosaveDelay
        self.now = now
        self.sortMode = settings.load().sortMode
        self.movesCheckedRowsDown = settings.load().movesCheckedRowsDown
    }

    /// Initial load: opens the most recently edited note.
    public func load() {
        reload()
        if let recent = activeNotes.max(by: { $0.updatedAt < $1.updatedAt }) {
            select(recent.id)
        }
    }

    public func reload() {
        perform("load your notes") {
            activeNotes = try repository.summaries(in: .active)
            visibleNotes = isSearching ? try repository.search(searchQuery, in: .active) : activeNotes
            trashed = try repository.summaries(in: .trashed).sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        }
        let active = Set(activeNotes.map(\.id))
        if !checkedNoteIDs.isSubset(of: active) { checkedNoteIDs.formIntersection(active) }
        regroup()
    }

    // MARK: Selection

    public func select(_ id: UUID?) {
        guard id != selectedNoteID || (id != nil && editor == nil) else { return }
        flush()
        selectedNoteID = id
        editor = nil
        guard let id else { return onNoteOpened(nil) }
        perform("open the note") {
            guard let note = try repository.note(id: id), !note.isTrashed else {
                selectedNoteID = nil
                return
            }
            editor = NoteEditorModel(
                note: note, repository: repository, autosaveDelay: autosaveDelay, now: now,
                onSaved: { [weak self] id in self?.editorSaved(id) }
            )
            editor?.movesCheckedRowsDown = movesCheckedRowsDown
            editor?.linkTitles = linkTitles
        }
        onNoteOpened(editor?.fullNote)
    }

    /// Keyboard navigation in the list (↑ / ↓).
    public func selectAdjacent(_ offset: Int) {
        let ordered = groups.all
        guard !ordered.isEmpty else { return }
        guard let current = selectedNoteID, let index = ordered.firstIndex(where: { $0.id == current }) else {
            select(ordered[offset > 0 ? 0 : ordered.count - 1].id)
            return
        }
        let target = min(max(index + offset, 0), ordered.count - 1)
        if target != index { select(ordered[target].id) }
    }

    public func requestSearchFocus() {
        searchFocusRequest += 1
    }

    // MARK: Commands

    /// ⌘N / FAB: creates an empty note at the top and focuses its first block.
    public func createNote() {
        flush()
        searchQuery = ""
        let timestamp = now()
        let note = Note(
            createdAt: timestamp,
            manualRank: ManualOrdering.rankForNewNote(existing: activeNotes),
            blocks: [NoteBlock(rank: Rank.initial)]
        )
        perform("create a note") { try repository.save(note) }
        reload()
        select(note.id)
        editor?.focusFirstBlock()
    }

    /// Saves a prepared note (e.g. created from an email) and opens it.
    public func addNote(_ note: Note) {
        flush()
        searchQuery = ""
        perform("create the note") { try repository.save(note) }
        reload()
        select(note.id)
        editor?.focusLastBlockEnd()
    }

    /// Markdown files (and plain text) as new notes at the top of the list;
    /// the last one opens. See `MarkdownDocument`. Returns how many were read.
    @discardableResult
    public func importMarkdownFiles(_ urls: [URL]) -> Int {
        flush()
        let accepted = MarkdownDocument.fileExtensions.union(["txt", "text"])
        let files = urls.filter { accepted.contains($0.pathExtension.lowercased()) }
        guard !files.isEmpty else {
            if !urls.isEmpty { errorMessage = "Plico opens Markdown files (.md) and plain text (.txt)." }
            return 0
        }
        searchQuery = ""
        var opened: UUID?
        var unreadable: [String] = []
        for url in files {
            guard let text = MarkdownDocument.text(of: url) else {
                unreadable.append(url.lastPathComponent)
                continue
            }
            let note = MarkdownDocument.note(from: text, fileName: url.lastPathComponent, createdAt: now(),
                                             manualRank: ManualOrdering.rankForNewNote(existing: activeNotes))
            perform("import \(url.lastPathComponent)") { try repository.save(note) }
            reload()
            opened = note.id
        }
        if !unreadable.isEmpty {
            errorMessage = "Couldn't read \(unreadable.joined(separator: ", ")): not text, or larger than 5 MB."
        }
        if let opened {
            select(opened)
            editor?.focusFirstBlock(scrollsIntoView: false)
        }
        return files.count - unreadable.count
    }

    public func duplicate(_ id: UUID) {
        flush()
        perform("duplicate the note") {
            guard let original = try repository.note(id: id) else { return }
            let copy = original.duplicated(now: now(), manualRank: ManualOrdering.rankAfter(id, existing: activeNotes))
            try repository.save(copy)
            reload()
            select(copy.id)
        }
    }

    public func togglePin(_ id: UUID) {
        perform("change the pin") {
            try repository.updateMetadata(id: id) { $0.isPinned.toggle() }
        }
        reload()
    }

    public func isPinned(_ id: UUID) -> Bool {
        summary(for: id)?.isPinned ?? false
    }

    /// Current list metadata for a note (pin, priority, dates).
    public func summary(for id: UUID) -> NoteSummary? {
        activeNotes.first { $0.id == id }
    }

    // MARK: Priority and dates (explicit user choices only)

    public func setPriority(_ priority: Priority, for id: UUID) {
        perform("change the priority") { try repository.updateMetadata(id: id) { $0.priority = priority } }
        reload()
    }

    /// When the user intends to work on the note. `nil` clears it.
    public func setPlannedDate(_ day: LocalDay?, for id: UUID) {
        perform("change the planned date") { try repository.updateMetadata(id: id) { $0.plannedDate = day } }
        reload()
    }

    /// The note's deadline. `nil` clears it.
    public func setDueDate(_ day: LocalDay?, for id: UUID) {
        perform("change the due date") { try repository.updateMetadata(id: id) { $0.dueDate = day } }
        reload()
    }

    public func moveToTrash(_ id: UUID) {
        if id == selectedNoteID { flush() }
        let ordered = groups.all
        let summary = activeNotes.first { $0.id == id }
        perform("move the note to Trash") { try repository.moveToTrash(id: id, at: now()) }
        reload()
        recentlyTrashed = summary
        recentlyTrashedIDs = summary == nil ? [] : [id]
        if id == selectedNoteID {
            // Select the neighbour so keyboard users keep their place.
            let position = ordered.firstIndex { $0.id == id } ?? 0
            let remaining = groups.all
            select(remaining.isEmpty ? nil : remaining[min(position, remaining.count - 1)].id)
        }
    }

    public func undoTrash() {
        guard let note = recentlyTrashed else { return }
        let ids = recentlyTrashedIDs.isEmpty ? [note.id] : recentlyTrashedIDs
        recentlyTrashed = nil
        recentlyTrashedIDs = []
        perform("restore the notes") { try ids.forEach { try repository.restore(id: $0) } }
        reload()
        select(note.id)
    }

    public func dismissUndo() {
        recentlyTrashed = nil
        recentlyTrashedIDs = []
    }

    // MARK: Several notes at once

    public func toggleChecked(_ id: UUID) {
        if checkedNoteIDs.contains(id) { checkedNoteIDs.remove(id) } else { checkedNoteIDs.insert(id) }
    }

    /// Ticks every note shown (all of them, or the search's).
    public func checkAllShown() {
        checkedNoteIDs = Set(groups.all.map(\.id))
    }

    public func clearChecked() {
        checkedNoteIDs = []
    }

    /// The ticked notes go to the Trash together, with one Undo for all of them.
    public func moveCheckedToTrash() {
        let ordered = groups.all
        let ids = ordered.map(\.id).filter(checkedNoteIDs.contains)
        guard !ids.isEmpty else { return }
        if ids.count == 1 {
            checkedNoteIDs = []
            return moveToTrash(ids[0])
        }
        let trashesOpenNote = selectedNoteID.map(ids.contains) ?? false
        if trashesOpenNote { flush() }
        let first = activeNotes.first { $0.id == ids[0] }
        let at = now()
        perform("move the notes to Trash") { try ids.forEach { try repository.moveToTrash(id: $0, at: at) } }
        checkedNoteIDs = []
        reload()
        recentlyTrashed = first
        recentlyTrashedIDs = ids
        if trashesOpenNote {
            // The first note left after them, or the one before, as for a single note.
            let position = ordered.firstIndex { $0.id == ids[0] } ?? 0
            let remaining = groups.all
            select(remaining.isEmpty ? nil : remaining[min(position, remaining.count - 1)].id)
        }
    }

    public func restore(_ id: UUID) {
        perform("restore the note") { try repository.restore(id: id) }
        recentlyTrashedIDs.removeAll { $0 == id }
        if recentlyTrashed?.id == id || (recentlyTrashed != nil && recentlyTrashedIDs.isEmpty) { dismissUndo() }
        reload()
    }

    public func deletePermanently(_ id: UUID) {
        onWillDeletePermanently([id])
        perform("delete the note") { try repository.deletePermanently(id: id) }
        recentlyTrashedIDs.removeAll { $0 == id }
        if recentlyTrashed?.id == id || (recentlyTrashed != nil && recentlyTrashedIDs.isEmpty) { dismissUndo() }
        reload()
    }

    public func emptyTrash() {
        onWillDeletePermanently(trashed.map(\.id))
        perform("empty the Trash") { try repository.emptyTrash() }
        dismissUndo()
        reload()
    }

    /// Drag within the pinned or unpinned group. Indexes refer to the list as shown.
    public func move(inPinnedGroup pinned: Bool, from source: IndexSet, to destination: Int) {
        guard canReorder else { return }
        if sortMode != .manual { adoptShownOrderAsManual() }
        let group = pinned ? groups.pinned : groups.others
        let updates = ManualOrdering.move(in: group, from: source, to: destination)
        perform("reorder notes") {
            for (id, rank) in updates {
                try repository.updateMetadata(id: id) { $0.manualRank = rank }
            }
        }
        reload()
    }

    /// Makes the order on screen the manual order, then switches to Manual sort,
    /// so a drag in another sort mode moves only the dragged note.
    private func adoptShownOrderAsManual() {
        let shown = groups.pinned + groups.others
        perform("reorder notes") {
            for (note, rank) in zip(shown, Rank.evenlySpaced(shown.count)) where note.manualRank != rank {
                try repository.updateMetadata(id: note.id) { $0.manualRank = rank }
            }
        }
        sortMode = .manual
        reload()
    }

    /// Drag and drop: places `id` before or after `targetID`.
    /// Notes only move within their own group (pinned or not).
    public func moveNote(_ id: UUID, relativeTo targetID: UUID, placeAfter: Bool) {
        guard canReorder, id != targetID else { return }
        for (pinned, group) in [(true, groups.pinned), (false, groups.others)] {
            guard let from = group.firstIndex(where: { $0.id == id }),
                  let target = group.firstIndex(where: { $0.id == targetID }) else { continue }
            move(inPinnedGroup: pinned, from: [from], to: placeAfter ? target + 1 : target)
            return
        }
    }

    /// A note dragged into the other group: pinned (or unpinned) and placed
    /// before or after `targetID` there; without a target, first in that group.
    /// Outside manual sort, the order on screen becomes the manual order first.
    public func moveNote(_ id: UUID, pinned: Bool, relativeTo targetID: UUID?, placeAfter: Bool) {
        guard canReorder, let current = summary(for: id) else { return }
        guard current.isPinned != pinned else {
            if let targetID { moveNote(id, relativeTo: targetID, placeAfter: placeAfter) }
            return
        }
        if sortMode != .manual { adoptShownOrderAsManual() }
        guard let moving = summary(for: id) else { return }
        let group = pinned ? groups.pinned : groups.others
        let destination = targetID.flatMap { target in group.firstIndex { $0.id == target }.map { placeAfter ? $0 + 1 : $0 } } ?? 0
        let updates = ManualOrdering.move(in: group + [moving], from: [group.count], to: destination)
        perform(pinned ? "pin the note" : "unpin the note") {
            try repository.updateMetadata(id: id) { note in
                note.isPinned = pinned
                if let rank = updates[id] { note.manualRank = rank }
            }
            for (other, rank) in updates where other != id {
                try repository.updateMetadata(id: other) { $0.manualRank = rank }
            }
        }
        reload()
    }

    /// Writes pending editor changes immediately (focus loss, quit, ⌘S, switching notes).
    public func flush() {
        editor?.flush()
    }

    // MARK: Changes from elsewhere

    /// A shared note changed elsewhere: `merge` gets its content here (the
    /// open editor's, with unsaved typing, when it's the open note) and gives
    /// back what it should be now.
    public func applyChanges(to id: UUID, at date: Date, _ merge: (Note) -> (title: String, blocks: [NoteBlock])?) {
        if let editor, editor.note.id == id {
            guard let merged = merge(editor.fullNote) else { return }
            editor.applyChangesFromElsewhere(title: merged.title, blocks: merged.blocks)
        } else {
            perform("update the shared note") {
                guard let note = try repository.note(id: id), let merged = merge(note) else { return }
                try repository.updateContent(id: id, title: merged.title, blocks: merged.blocks, updatedAt: max(date, note.updatedAt))
            }
        }
        reload()
    }

    /// A shared note that arrived from someone else.
    public func addSharedNote(_ note: Note) {
        perform("add the shared note") {
            var note = note
            note.manualRank = ManualOrdering.rankForNewNote(existing: activeNotes)
            try repository.save(note)
        }
        reload()
    }

    // MARK: Private

    private func editorSaved(_ id: UUID) {
        reload()
        if let editor, editor.note.id == id { onNoteSaved(editor.fullNote) }
    }

    private func regroup() {
        groups = NoteSorter.grouped(visibleNotes, by: sortMode)
    }

    private func perform(_ action: String, _ body: () throws -> Void) {
        do {
            try body()
        } catch {
            errorMessage = "Couldn't \(action). \(error.localizedDescription)"
            Log.persistence.error("Failed to \(action, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
