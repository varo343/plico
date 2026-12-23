import Foundation
import Observation

/// Where the caret should go next. `token` makes repeated requests distinct.
public struct FocusRequest: Equatable, Sendable {
    public var blockID: UUID
    public var offset: Int
    /// Length of the selection to restore (0 = caret only).
    public var length: Int
    /// False when the caret should not pull the view (e.g. opening a note).
    public var scrollsIntoView: Bool
    /// The caret goes into the block's nested text instead of its main text.
    public var isDetail: Bool
    public var token = UUID()

    /// Use `Int.max` to place the caret at the end of the block.
    public init(blockID: UUID, offset: Int, length: Int = 0, scrollsIntoView: Bool = true, isDetail: Bool = false) {
        self.blockID = blockID
        self.offset = offset
        self.length = length
        self.scrollsIntoView = scrollsIntoView
        self.isDetail = isDetail
    }
}

/// The current text selection inside one block (UTF-16 range).
public struct BlockSelection: Equatable, Sendable {
    public var blockID: UUID
    public var range: Range<Int>
    /// The selection is in the block's nested text.
    public var isDetail = false
}

/// The open slash menu: which block, the typed "/query" and the choices.
public struct SlashMenuState: Equatable {
    public var blockID: UUID
    public var range: Range<Int>
    public var query: String
    public var commands: [SlashCommand]
    public var highlighted: Int
    /// Screen rect of the "/" (where the menu is anchored).
    public var anchor: CGRect?
}

/// Asks a block's tag control to open its picker (e.g. from "/custom").
public struct TagPickerRequest: Equatable, Sendable {
    public var blockID: UUID
    public var token = UUID()
}

/// State for the ⌘K link sheet.
public struct LinkDraft: Equatable, Sendable {
    public var blockID: UUID
    public var range: Range<Int>
    public var url: String
    public var hasExistingLink: Bool
    /// The link is in the block's nested text.
    public var isDetail = false
}

/// Where the caret should go in a table: a cell, and an offset in its text
/// (`Int.max` is its end). `token` makes repeated requests distinct.
public struct TableFocusRequest: Equatable, Sendable {
    public var cell: TableCellPosition
    public var offset: Int
    public var length: Int
    public var token = UUID()

    public init(cell: TableCellPosition, offset: Int, length: Int = 0) {
        self.cell = cell
        self.offset = offset
        self.length = length
    }
}

/// Moving the caret out of a table cell with the keyboard.
public enum TableCellMove: Sendable {
    /// Tab / ⇧Tab: the next or previous cell, row by row. Tab in the last cell adds a row.
    case next, previous
    /// ↑ on a cell's first line, ↓ (or Return) on its last: the cell above or below,
    /// out of the table past its edge.
    case up, down
    /// ← at a cell's start, → at its end: the neighbouring cell's end or start.
    case left, right
}

/// Editing session for one note: holds the working copy, applies edits, keeps
/// note-level undo/redo, and autosaves with a short debounce. Content is written
/// through `updateContent`, so metadata changed elsewhere is never overwritten.
///
/// A note with several pages is edited one page at a time: `note` holds the
/// page shown (its blocks all on page 0 there), the other pages wait aside
/// untouched, and saving puts them back together (`fullNote`).
@MainActor
@Observable
public final class NoteEditorModel {
    public private(set) var note: Note
    /// The page shown, counted from 0.
    public private(set) var currentPage = 0
    /// How many pages the note has (at least one).
    public private(set) var pageCount = 1
    /// The last turn went forward (the page comes in from the right).
    public private(set) var turnsForward = true
    /// The blocks of every page but the one shown, with their page numbers.
    @ObservationIgnored private var otherPages: [NoteBlock] = []
    public var focusRequest: FocusRequest?
    /// Non-nil while the latest changes are not persisted. Cleared only by a successful save.
    public private(set) var saveError: String?
    public private(set) var hasUnsavedChanges = false
    public private(set) var canUndo = false
    public private(set) var canRedo = false
    /// True while some text is selected (shows the formatting bar).
    public private(set) var hasTextSelection = false
    /// Marks shared by the current selection, for toolbar state.
    public private(set) var selectionMarks: Set<InlineMark> = []
    /// Block containing the caret; target of block commands.
    public private(set) var activeBlockID: UUID?
    /// Text selected across several blocks (nil when the selection is inside one block).
    public private(set) var rangeSelection: BlockRangeSelection? {
        // Ending a multi-row selection ends the rows picked by their grips too.
        didSet { if rangeSelection == nil, oldValue != nil, selectedRowIDs.count > 1 { selectedRowIDs = [] } }
    }
    /// Whole rows picked by clicking their grip (⇧-click: every row up to it).
    /// They show selected, keep the formatting bar up, and drag together.
    public private(set) var selectedRowIDs: [UUID] = []
    /// The row a ⇧-click on a grip extends from.
    @ObservationIgnored private var rowAnchorID: UUID?
    public var linkDraft: LinkDraft?
    public var tagPickerRequest: TagPickerRequest?
    public private(set) var slashMenu: SlashMenuState?
    /// Blocks whose nested text is shown. Not saved: notes open collapsed.
    public private(set) var expandedDetails: Set<UUID> = []
    /// A dismissed (Esc) "/" stays dismissed until the caret leaves it.
    @ObservationIgnored private var dismissedSlash: (blockID: UUID, location: Int)?
    /// Keeps the formatting bar visible without a selection (toolbar toggle).
    public var showsFormattingBar = false
    /// The formatting bar is up: text or rows are selected, or the "Aa" toggle is on.
    public var showsFormatting: Bool { hasTextSelection || showsFormattingBar || !selectedRowIDs.isEmpty }
    public var linkError: String?

    @ObservationIgnored private let repository: NoteRepository
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let autosaveDelay: Duration
    @ObservationIgnored private let onSaved: (UUID) -> Void
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var history = EditHistory()
    /// Updated on every caret move; not observed to avoid re-rendering per keystroke.
    @ObservationIgnored private(set) var selection: BlockSelection?
    /// Checked rows move to the bottom of their list (a preference, see `NotesModel`).
    @ObservationIgnored public var movesCheckedRowsDown = true
    /// The row whose menu is open (right click): it's shown selected.
    public private(set) var menuRowID: UUID?
    /// The table cell with the caret (its block is then `activeBlockID`); the
    /// table shows its tools while one of its cells has it.
    public private(set) var activeTableCell: TableCellPosition?
    /// Where a table's cell views should put the caret next.
    public private(set) var tableFocusRequest: TableFocusRequest?
    /// The caret in a table cell; not observed (it moves on every keystroke).
    @ObservationIgnored private var cellSelection: (cell: TableCellPosition, range: Range<Int>)?
    /// Asks the user for picture files (an open panel); set by the editor view.
    @ObservationIgnored public var imagePicker: (@MainActor () async -> [NoteImage])?
    /// Reads page titles for pasted links named after their address; nil reads none.
    @ObservationIgnored public var linkTitles: (any LinkTitleFetching)?

    public init(
        note: Note,
        repository: NoteRepository,
        autosaveDelay: Duration = .milliseconds(400),
        now: @escaping () -> Date = Date.init,
        onSaved: @escaping (UUID) -> Void = { _ in }
    ) {
        let pages = note.pages
        var firstPage = note
        firstPage.blocks = pages[0]
        self.note = BlockEditing.ensuringEditableBlock(firstPage)
        self.pageCount = pages.count
        self.otherPages = note.blocks.filter { $0.page != 0 }
        self.repository = repository
        self.autosaveDelay = autosaveDelay
        self.now = now
        self.onSaved = onSaved
    }

    /// Font preset shared by the selection (or the caret's run), for menu check marks.
    public var selectionFontFamily: FontFamilyPreset? {
        selectionRuns.map(\.fontFamily).allEqual ?? nil
    }

    public var selectionFontSize: FontSizePreset? {
        selectionRuns.map(\.fontSize).allEqual ?? nil
    }

    private var selectionRuns: [TextRun] {
        if let rangeSelection {
            return BlockEditing.copiedParagraphs(note, selection: rangeSelection).flatMap(\.content.runs)
        }
        guard let selection, let block = note.blocks.first(where: { $0.id == selection.blockID }) else { return [] }
        let text = selection.isDetail ? block.detail : block.content
        let range = selection.range.isEmpty ? 0..<text.utf16Length : selection.range
        return text.split(atUTF16Offset: range.lowerBound).tail.split(atUTF16Offset: range.count).head.runs
    }

    public var activeBlock: NoteBlock? {
        activeBlockID.flatMap { id in note.blocks.first { $0.id == id } }
    }

    // MARK: Text edits

    public func setTitle(_ title: String) {
        guard title != note.title else { return }
        note.title = title
        markChanged()
    }

    /// Typing inside one block. Consecutive typing is one undo step.
    public func setContent(_ content: RichText, ofBlock id: UUID) {
        guard let index = index(of: id), note.blocks[index].content != content else { return }
        recordUndo(.typing(blockID: id))
        note.blocks[index].content = content
        markChanged()
    }

    /// Called by the text view whenever the caret or selection changes.
    public func updateSelection(blockID: UUID, range: Range<Int>) {
        leaveTableCell()
        let newSelection = BlockSelection(blockID: blockID, range: range)
        if let selection, selection.blockID != blockID || abs(selection.range.lowerBound - range.lowerBound) > 1 {
            history.breakCoalescing() // caret jumped: start a new undo step
        }
        selection = newSelection
        // A multi-block selection owns the toolbar state until it is cleared.
        guard rangeSelection == nil else { return }
        // A row picked by its grip stays selected only while all its text is.
        if !selectedRowIDs.isEmpty,
           selectedRowIDs != [blockID] || range != 0..<(index(of: blockID).map { note.blocks[$0].content.utf16Length } ?? 0) {
            selectedRowIDs = []
        }
        if activeBlockID != blockID { activeBlockID = blockID }
        let hasSelection = !range.isEmpty
        if hasTextSelection != hasSelection { hasTextSelection = hasSelection }
        let marks = index(of: blockID).map { note.blocks[$0].content.commonMarks(in: range) } ?? []
        if selectionMarks != marks { selectionMarks = marks }
    }

    // MARK: Inline formatting

    /// Toggles `mark` on a non-empty range. (Empty selections change typing
    /// attributes in the text view instead.)
    public func toggleMark(_ mark: InlineMark, blockID: UUID, range: Range<Int>, inDetail: Bool = false) {
        if rangeSelection != nil, !inDetail {
            toggleMarkInRangeSelection(mark)
            return
        }
        guard !range.isEmpty else { return }
        transformContent(of: blockID, inDetail: inDetail, keepingSelection: range) { $0.toggling(mark, in: range) }
    }

    /// Font family preset. With no selection, applies to the whole block.
    public func setFontFamily(_ family: FontFamilyPreset?) {
        if rangeSelection != nil { return transformRangeSelection { $0.fontFamily = family } }
        guard let (id, range, inDetail) = formattingTarget() else { return }
        transformContent(of: id, inDetail: inDetail, keepingSelection: selection?.range) { $0.transformingRuns(in: range) { $0.fontFamily = family } }
    }

    /// Text size preset. With no selection, applies to the whole block.
    public func setFontSize(_ size: FontSizePreset?) {
        if rangeSelection != nil { return transformRangeSelection { $0.fontSize = size } }
        guard let (id, range, inDetail) = formattingTarget() else { return }
        transformContent(of: id, inDetail: inDetail, keepingSelection: selection?.range) { $0.transformingRuns(in: range) { $0.fontSize = size } }
    }

    // MARK: Links

    public func beginLinkEditing(blockID: UUID, range: Range<Int>, inDetail: Bool = false) {
        guard let index = index(of: blockID) else { return }
        let text = inDetail ? note.blocks[index].detail : note.blocks[index].content
        let existing = text.commonLink(in: range)
        linkError = nil
        linkDraft = LinkDraft(blockID: blockID, range: range, url: existing?.absoluteString ?? "", hasExistingLink: existing != nil,
                              isDetail: inDetail)
    }

    /// Applies the draft. Returns false (and sets `linkError`) for invalid or unsafe URLs.
    @discardableResult
    public func commitLink() -> Bool {
        guard let draft = linkDraft else { return false }
        guard let url = LinkValidator.validated(draft.url) else {
            linkError = "Enter a web address (https://…) or an email address."
            return false
        }
        linkDraft = nil
        linkError = nil
        if draft.range.isEmpty {
            // No selection: insert the address itself as linked text.
            let text = RichText(runs: [TextRun(url.absoluteString, link: url)])
            let end = draft.range.lowerBound + text.utf16Length
            transformContent(of: draft.blockID, inDetail: draft.isDetail, keepingSelection: end..<end) { $0.replacing(draft.range, with: text) }
        } else {
            transformContent(of: draft.blockID, inDetail: draft.isDetail, keepingSelection: draft.range) {
                $0.transformingRuns(in: draft.range) { $0.link = url }
            }
        }
        return true
    }

    public func removeLink() {
        guard let draft = linkDraft else { return }
        linkDraft = nil
        transformContent(of: draft.blockID, inDetail: draft.isDetail, keepingSelection: draft.range) {
            $0.transformingRuns(in: draft.range) { $0.link = nil }
        }
    }

    public func cancelLinkEditing() {
        linkDraft = nil
        linkError = nil
        if let selection {
            focus(selection.blockID, offset: selection.range.lowerBound, length: selection.range.count, isDetail: selection.isDetail)
        }
    }

    // MARK: Block commands

    /// Checking a row also moves it below its list's open rows (unchecking
    /// brings it back up) when `movesCheckedRowsDown` is on. One undo step.
    public func toggleChecked(_ id: UUID) {
        guard let index = index(of: id), note.blocks[index].type == .checklistItem else { return }
        recordUndo(.structural)
        note.blocks[index].isChecked.toggle()
        if movesCheckedRowsDown, let settled = BlockEditing.settlingChecked(note, blockID: id) { note = settled }
        markChanged()
    }

    /// Sorts the note's lists, or only the selected rows when several are selected.
    public func sortRows(by order: RowSortOrder, reversed: Bool = false) {
        let scope = rangeSelection.map { Set(BlockEditing.segments(of: $0, in: note).map(\.blockID)) }
        guard let sorted = BlockEditing.sortRows(note, by: order, reversed: reversed, within: scope) else { return }
        recordUndo(.structural)
        note = sorted
        rangeSelection = nil
        markChanged()
        if let id = activeBlockID { refocusBlock(id) }
    }

    /// Sets or clears (`nil`) a block's tag. Defaults to the block with the caret.
    public func setBlockTag(_ tag: BlockTag?, blockID: UUID? = nil) {
        guard let id = blockID ?? activeBlockID else { return }
        // Choosing the tag the block already has still returns the caret to it.
        if !applyKeepingCaret(on: id, { BlockEditing.setTag($0, blockID: id, to: tag) }) { refocusBlock(id) }
    }

    /// Opens the tag picker next to the block.
    public func requestTagPicker(blockID: UUID? = nil) {
        guard let id = blockID ?? activeBlockID, index(of: id) != nil else { return }
        tagPickerRequest = TagPickerRequest(blockID: id)
    }

    /// Custom tags already used in this note, most used first, for quick reuse.
    public var customTagSuggestions: [String] {
        var counts: [String: Int] = [:]
        for block in note.blocks {
            if case .custom(let name)? = block.tag { counts[name, default: 0] += 1 }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.localizedCompare($1.key) == .orderedAscending }.map(\.key)
    }

    /// Puts the caret back in the block (e.g. after closing the tag picker).
    public func refocusBlock(_ id: UUID) {
        let current = selection?.blockID == id ? selection : nil
        let range = current?.range ?? 0..<0
        focus(id, offset: range.lowerBound, length: range.count, isDetail: current?.isDetail ?? false)
    }

    // MARK: Nested text

    public func isDetailExpanded(_ id: UUID) -> Bool {
        expandedDetails.contains(id)
    }

    /// The disclosure button: shows or hides a block's nested text. Showing a
    /// block without any puts the caret in it, ready to write.
    public func toggleDetail(_ id: UUID) {
        guard let index = index(of: id) else { return }
        if expandedDetails.contains(id) {
            collapseDetail(id)
        } else {
            expandedDetails.insert(id)
            if note.blocks[index].detail.isEmpty { focus(id, offset: 0, isDetail: true) }
        }
    }

    /// Format ▸ Nested Text (⌥⌘N): from a block, opens its nested text and puts
    /// the caret there; from inside the nested text, hides it and goes back.
    public func toggleNestedText() {
        guard let id = activeBlockID, let index = index(of: id) else { return }
        if selection?.blockID == id, selection?.isDetail == true {
            collapseDetail(id)
        } else {
            expandedDetails.insert(id)
            focus(id, offset: note.blocks[index].detail.utf16Length, isDetail: true)
        }
    }

    /// Hides a block's nested text; a caret inside it moves to the end of the block.
    public func collapseDetail(_ id: UUID) {
        guard expandedDetails.remove(id) != nil else { return }
        if selection?.blockID == id, selection?.isDetail == true, let index = index(of: id) {
            selection = BlockSelection(blockID: id, range: note.blocks[index].content.utf16Length..<note.blocks[index].content.utf16Length)
            focus(id, offset: .max)
        }
    }

    /// Typing in a block's nested text. Consecutive typing is one undo step.
    public func setDetail(_ detail: RichText, ofBlock id: UUID) {
        guard let index = index(of: id), note.blocks[index].detail != detail else { return }
        recordUndo(.typingDetail(blockID: id))
        note.blocks[index].detail = detail
        markChanged()
    }

    /// Deletes a block's nested text (undoable) and returns the caret to the block.
    public func removeDetail(_ id: UUID) {
        guard let index = index(of: id) else { return }
        expandedDetails.remove(id)
        if let updated = BlockEditing.setDetail(note, blockID: id, to: .empty) {
            recordUndo(.structural)
            note = updated
            markChanged()
        }
        focus(id, offset: note.blocks[index].content.utf16Length)
    }

    /// Caret or selection moved inside a block's nested text.
    public func updateDetailSelection(blockID: UUID, range: Range<Int>) {
        leaveTableCell()
        let newSelection = BlockSelection(blockID: blockID, range: range, isDetail: true)
        if let selection, selection.blockID != blockID || !selection.isDetail || abs(selection.range.lowerBound - range.lowerBound) > 1 {
            history.breakCoalescing()
        }
        selection = newSelection
        guard rangeSelection == nil else { return }
        if !selectedRowIDs.isEmpty { selectedRowIDs = [] }
        if activeBlockID != blockID { activeBlockID = blockID }
        if hasTextSelection != !range.isEmpty { hasTextSelection = !range.isEmpty }
        let marks = index(of: blockID).map { note.blocks[$0].detail.commonMarks(in: range) } ?? []
        if selectionMarks != marks { selectionMarks = marks }
    }

    /// Paste inside nested text: everything stays in it, one line per paragraph.
    public func pasteIntoDetail(_ paragraphs: [PastedParagraph], blockID: UUID, range: Range<Int>) {
        guard let index = index(of: blockID), !paragraphs.isEmpty else { return }
        let inserted = BlockEditing.nestedText(from: paragraphs)
        let detail = note.blocks[index].detail.replacing(range, with: inserted)
        guard let updated = BlockEditing.setDetail(note, blockID: blockID, to: detail) else { return }
        recordUndo(.structural)
        note = updated
        markChanged()
        focus(blockID, offset: range.lowerBound + inserted.utf16Length, isDetail: true)
        nameLinks(in: paragraphs)
    }

    /// Backspace at the start of nested text: empty nested text closes, and the
    /// caret returns to the end of the block. Returns false when nothing happened.
    @discardableResult
    public func backspaceAtDetailStart(_ id: UUID) -> Bool {
        guard let index = index(of: id), note.blocks[index].detail.isEmpty else { return false }
        collapseDetail(id)
        focus(id, offset: .max)
        return true
    }

    /// Enter.
    public func splitBlock(_ id: UUID, atUTF16Offset offset: Int) {
        apply { try BlockEditing.split($0, blockID: id, atUTF16Offset: offset) }
    }

    /// Backspace at the start of a block. Returns false when nothing changed.
    @discardableResult
    public func mergeBlockWithPrevious(_ id: UUID) -> Bool {
        var changed = false
        apply { note in
            let result = try BlockEditing.mergeWithPrevious(note, blockID: id)
            changed = result != nil
            return result
        }
        return changed
    }

    public func setBlockType(_ type: BlockType, blockID: UUID? = nil) {
        if blockID == nil, let selection = rangeSelection {
            // Every block the selection touches changes kind; the selection stays.
            let ids = BlockEditing.segments(of: selection, in: note).map(\.blockID)
            let updated = ids.reduce(note) { note, id in BlockEditing.setType(note, blockID: id, to: type) ?? note }
            guard updated != note else { return }
            recordUndo(.structural)
            note = updated
            markChanged()
            return
        }
        guard let id = blockID ?? activeBlockID else { return }
        applyKeepingCaret(on: id) { BlockEditing.setType($0, blockID: id, to: type) }
    }

    /// Tab (+1) / Shift+Tab (-1). Returns false for blocks that can't indent.
    @discardableResult
    public func indentBlock(_ id: UUID, by delta: Int) -> Bool {
        applyKeepingCaret(on: id) { BlockEditing.indent($0, blockID: id, by: delta) }
    }

    /// Move Up (-1) / Move Down (+1); keeps the caret in the moved block.
    @discardableResult
    public func moveBlock(_ id: UUID? = nil, by offset: Int) -> Bool {
        guard let id = id ?? activeBlockID else { return false }
        return applyKeepingCaret(on: id) { BlockEditing.move($0, blockID: id, by: offset) }
    }

    /// Drag and drop.
    public func moveBlock(_ id: UUID, relativeTo targetID: UUID, placeAfter: Bool) {
        applyKeepingCaret(on: id) { BlockEditing.move($0, blockID: id, relativeTo: targetID, placeAfter: placeAfter) }
    }

    /// Several selected rows dragged together: one undo step, and they stay selected.
    public func moveBlocks(_ ids: [UUID], relativeTo targetID: UUID, placeAfter: Bool) {
        guard ids.count > 1 else {
            if let id = ids.first { moveBlock(id, relativeTo: targetID, placeAfter: placeAfter) }
            return
        }
        guard let updated = BlockEditing.move(note, blockIDs: ids, relativeTo: targetID, placeAfter: placeAfter) else { return }
        recordUndo(.structural)
        note = BlockEditing.normalizingRanks(updated)
        markChanged()
        // Still contiguous and in the same order, so a selection across them still holds.
        if selectedRowIDs == ids { selectRows(ids) }
    }

    /// Dropped onto another row: the block becomes hidden nested text of that
    /// row, which stays collapsed. The caret goes to the end of that row.
    public func nestBlock(_ id: UUID, into targetID: UUID) {
        guard let updated = BlockEditing.nest(note, blockID: id, into: targetID) else { return }
        recordUndo(.structural)
        note = updated
        expandedDetails.remove(id)
        if rangeSelection.map({ [$0.anchor.blockID, $0.focus.blockID].contains(id) }) == true { rangeSelection = nil }
        markChanged()
        focus(targetID, offset: .max)
    }

    /// A nested row dragged out between rows: it becomes a block again, and the
    /// caret goes to its end.
    public func unnestRow(_ row: Range<Int>, of id: UUID, relativeTo targetID: UUID, placeAfter: Bool) {
        guard let result = BlockEditing.unnest(note, blockID: id, row: row, relativeTo: targetID, placeAfter: placeAfter) else { return }
        recordUndo(.structural)
        note = BlockEditing.normalizingRanks(result.note)
        finishMovingNestedRow(from: id)
        focus(result.focusBlockID, offset: result.focusOffset)
    }

    /// A nested row dragged onto another row: it moves into that row's nested
    /// text, which stays collapsed.
    public func moveNestedRow(_ row: Range<Int>, of id: UUID, into targetID: UUID) {
        guard let updated = BlockEditing.moveNestedRow(note, blockID: id, row: row, into: targetID) else { return }
        recordUndo(.structural)
        note = updated
        finishMovingNestedRow(from: id)
        focus(targetID, offset: .max)
    }

    // MARK: Columns

    /// Format ▸ Move to Right / Left Column: the block with the caret, or every
    /// block of a multi-block selection, goes to the end of that column. The
    /// first move right starts the right column; emptying the left one ends it.
    public func moveSelection(toColumn column: Int) {
        let ids = rangeSelection.map { BlockEditing.segments(of: $0, in: note).map(\.blockID) } ?? activeBlockID.map { [$0] } ?? []
        moveBlocks(ids, toColumn: column)
    }

    /// A block dragged beside the note, or into the other column's empty space.
    public func moveBlocks(_ ids: [UUID], toColumn column: Int) {
        guard let updated = BlockEditing.moveToColumn(note, blockIDs: ids, column: column) else { return }
        recordUndo(.structural)
        note = updated
        rangeSelection = nil
        markChanged()
        if let id = activeBlockID, ids.contains(id) { refocusBlock(id) } else if let id = ids.last { focus(id, offset: .max) }
    }

    // MARK: Row tools

    public func setMenuRow(_ id: UUID?) {
        if menuRowID != id { menuRowID = id }
    }

    /// The row menu's Duplicate (⇧⌘D): a copy right below; the caret goes to its end.
    public func duplicateBlock(_ id: UUID? = nil) {
        guard let id = id ?? activeBlockID else { return }
        apply { BlockEditing.duplicate($0, blockID: id) }
    }

    /// ⌥-drag: a copy dropped before or after another row (the original stays).
    public func duplicateBlock(_ id: UUID, relativeTo targetID: UUID, placeAfter: Bool) {
        apply { BlockEditing.duplicate($0, blockID: id, relativeTo: targetID, placeAfter: placeAfter) }
    }

    /// ⌥-drag beside the note: a copy starts (or ends) that column.
    public func duplicateBlock(_ id: UUID, toColumn column: Int) {
        apply { BlockEditing.duplicate($0, blockID: id, toColumn: column) }
    }

    /// ⌥-drag of several selected rows: copies of all of them, one undo step.
    public func duplicateBlocks(_ ids: [UUID], relativeTo targetID: UUID, placeAfter: Bool) {
        apply { BlockEditing.duplicate($0, blockIDs: ids, relativeTo: targetID, placeAfter: placeAfter) }
    }

    public func duplicateBlocks(_ ids: [UUID], toColumn column: Int) {
        apply { BlockEditing.duplicate($0, blockIDs: ids, toColumn: column) }
    }

    /// Copy Row: whole blocks, with their kind, tag, nested text and picture.
    public func paragraphs(ofBlocks ids: [UUID]) -> [PastedParagraph] {
        BlockEditing.paragraphs(of: note, blockIDs: ids)
    }

    // MARK: Pictures

    /// Pictures dropped or pasted at a block go in before or after it (taking
    /// its place when it is an empty line). The caret goes to the last caption.
    @discardableResult
    public func insertImages(_ images: [NoteImage], relativeTo targetID: UUID, placeAfter: Bool) -> Bool {
        var inserted = false
        apply { note in
            let result = BlockEditing.insertImages(note, images, relativeTo: targetID, placeAfter: placeAfter)
            inserted = result != nil
            return result
        }
        return inserted
    }

    /// Markdown files dropped on the note: their content, as blocks before or
    /// after `targetID`, in one undo step. False when none could be read.
    @discardableResult
    public func insertMarkdownFiles(_ urls: [URL], relativeTo targetID: UUID, placeAfter: Bool) -> Bool {
        let blocks = urls.filter(MarkdownDocument.isReadable).compactMap(MarkdownDocument.text(of:)).flatMap(MarkdownDocument.blocks(from:))
        guard !blocks.isEmpty, let result = BlockEditing.insertBlocks(note, blocks, relativeTo: targetID, placeAfter: placeAfter) else { return false }
        recordUndo(.structural)
        note = BlockEditing.normalizingRanks(result.note)
        markChanged()
        focus(result.focusBlockID, offset: result.focusOffset)
        return true
    }

    /// Pictures dropped beside a one-column note start its right column.
    @discardableResult
    public func insertImagesInNewColumn(_ images: [NoteImage]) -> Bool {
        var inserted = false
        apply { note in
            let result = BlockEditing.insertImagesInNewColumn(note, images)
            inserted = result != nil
            return result
        }
        return inserted
    }

    /// Format ▸ Insert Image… and "/image": asks for pictures, then puts them
    /// in below the block with the caret.
    public func chooseImages(for blockID: UUID? = nil) {
        guard let picker = imagePicker, let id = blockID ?? activeBlockID ?? note.blocks.last?.id else { return }
        Task { [weak self] in
            let images = await picker()
            guard let self, !images.isEmpty else { return }
            self.insertImages(images, relativeTo: self.index(of: id) != nil ? id : (self.note.blocks.last?.id ?? id), placeAfter: true)
        }
    }

    /// A picture resized by its corner (one undo step per drag); nil goes
    /// back to its own size.
    public func setImageWidth(_ width: Double?, of id: UUID) {
        guard let updated = BlockEditing.setImageWidth(note, blockID: id, to: width) else { return }
        recordUndo(.structural)
        note = updated
        markChanged()
    }

    /// The picture's delete button: an image block goes; a row keeps its text
    /// and loses its attached picture. Undoable.
    public func deleteImage(of id: UUID) {
        guard let index = index(of: id) else { return }
        if note.blocks[index].type == .image { return deleteBlock(id) }
        guard let updated = BlockEditing.removeAttachedImage(note, from: id) else { return }
        recordUndo(.structural)
        note = updated
        markChanged()
    }

    /// A row's picture dragged out between rows becomes an image block there.
    public func detachImage(from rowID: UUID, relativeTo targetID: UUID, placeAfter: Bool) {
        apply { BlockEditing.detachImage($0, from: rowID, relativeTo: targetID, placeAfter: placeAfter) }
    }

    /// A row's picture dragged onto another row.
    public func moveAttachedImage(from rowID: UUID, to targetID: UUID) {
        guard let updated = BlockEditing.moveAttachedImage(note, from: rowID, to: targetID) else { return }
        recordUndo(.structural)
        note = updated
        markChanged()
    }

    // MARK: Tables

    /// The grid of table block `id`.
    public func table(of id: UUID) -> NoteTable? {
        index(of: id).flatMap { note.blocks[$0].type == .table ? note.blocks[$0].table : nil }
    }

    /// Format ▸ Insert Table: an empty table (a header row and two rows of
    /// three columns) below the block with the caret, or in place of an empty
    /// line. The caret goes to its first cell. One undo step.
    public func insertTable(_ table: NoteTable = .empty(), relativeTo blockID: UUID? = nil) {
        let target = blockID ?? activeBlockID ?? note.blocks.last?.id
        guard let target, let result = BlockEditing.insertTable(note, table, relativeTo: target, placeAfter: true) else { return }
        recordUndo(.structural)
        note = BlockEditing.normalizingRanks(result.note)
        markChanged()
        focusTableCell(TableCellPosition(blockID: result.focusBlockID, row: 0, column: 0), offset: 0)
    }

    /// Typing in a cell. Consecutive typing in one cell is one undo step.
    public func setTableCell(_ content: RichText, at cell: TableCellPosition) {
        guard let index = index(of: cell.blockID), var table = note.blocks[index].table,
              cell.row < table.rowCount, cell.column < table.columnCount, table[cell.row, cell.column] != content else { return }
        recordUndo(.typingCell(cell))
        table[cell.row, cell.column] = content
        note.blocks[index].table = table
        markChanged()
    }

    /// The caret moved in a cell (or a cell took it).
    public func updateTableCellSelection(_ cell: TableCellPosition, range: Range<Int>) {
        if let current = cellSelection, current.cell == cell, abs(current.range.lowerBound - range.lowerBound) <= 1 {
            // Still typing in the same cell.
        } else {
            history.breakCoalescing()
        }
        cellSelection = (cell, range)
        selection = nil
        clearRangeSelection()
        if !selectedRowIDs.isEmpty { selectedRowIDs = [] }
        if activeTableCell != cell { activeTableCell = cell }
        if activeBlockID != cell.blockID { activeBlockID = cell.blockID }
        if hasTextSelection != !range.isEmpty { hasTextSelection = !range.isEmpty }
        let marks = table(of: cell.blockID)?[cell.row, cell.column].commonMarks(in: range) ?? []
        if selectionMarks != marks { selectionMarks = marks }
    }

    /// The caret left the table for a block's text.
    private func leaveTableCell() {
        cellSelection = nil
        if activeTableCell != nil { activeTableCell = nil }
    }

    /// Puts the caret in a cell (`Int.max`: at the end of its text).
    public func focusTableCell(_ cell: TableCellPosition, offset: Int, length: Int = 0) {
        if activeTableCell != cell { activeTableCell = cell }
        if activeBlockID != cell.blockID { activeBlockID = cell.blockID }
        tableFocusRequest = TableFocusRequest(cell: cell, offset: offset, length: length)
    }

    /// ↑ from a table's caption: its last row.
    public func focusTableFromCaption(_ id: UUID) {
        guard let table = table(of: id) else {
            focusPrevious(before: id)
            return
        }
        focusTableCell(TableCellPosition(blockID: id, row: table.rowCount - 1, column: 0), offset: .max)
    }

    /// Keyboard moves between cells (see `TableCellMove`). Returns false when
    /// nothing happens (⇧Tab in the first cell of the note's first block).
    @discardableResult
    public func moveFromTableCell(_ cell: TableCellPosition, _ move: TableCellMove) -> Bool {
        guard let table = table(of: cell.blockID) else { return false }
        var row = cell.row
        var column = cell.column
        var offset = Int.max
        switch move {
        case .next, .right:
            offset = move == .right ? 0 : .max
            if column + 1 < table.columnCount {
                column += 1
            } else if row + 1 < table.rowCount {
                row += 1
                column = 0
            } else if move == .next {
                // Tab in the last cell: a new row, as in Numbers and Word.
                editTable(cell.blockID) { $0.insertRow(at: $0.rowCount) }
                guard let grown = self.table(of: cell.blockID), grown.rowCount > table.rowCount else { return false }
                focusTableCell(TableCellPosition(blockID: cell.blockID, row: row + 1, column: 0), offset: 0)
                return true
            } else {
                focus(cell.blockID, offset: 0) // the caption
                return true
            }
        case .previous, .left:
            if column > 0 {
                column -= 1
            } else if row > 0 {
                row -= 1
                column = table.columnCount - 1
            } else {
                return move == .left ? focusPrevious(before: cell.blockID) : false
            }
        case .up:
            guard row > 0 else { return focusPrevious(before: cell.blockID) }
            row -= 1
        case .down:
            guard row + 1 < table.rowCount else {
                focus(cell.blockID, offset: 0) // the caption, then the blocks below
                return true
            }
            row += 1
            offset = 0
        }
        focusTableCell(TableCellPosition(blockID: cell.blockID, row: row, column: column), offset: offset)
        return true
    }

    /// One undo step for any change to a table's grid. `focus` (clamped to the
    /// new grid) gets the caret afterwards; `range` is selected in it.
    public func editTable(_ id: UUID, focus cell: TableCellPosition? = nil, selecting range: Range<Int>? = nil,
                          _ change: (inout NoteTable) -> Void) {
        guard let index = index(of: id), note.blocks[index].type == .table, var table = note.blocks[index].table else { return }
        let before = table
        change(&table)
        guard table != before else { return }
        recordUndo(.structural)
        note.blocks[index].table = table
        markChanged()
        guard let cell else { return }
        let clamped = TableCellPosition(blockID: id, row: min(max(cell.row, 0), table.rowCount - 1),
                                        column: min(max(cell.column, 0), table.columnCount - 1))
        focusTableCell(clamped, offset: range?.lowerBound ?? .max, length: range?.count ?? 0)
    }

    /// ⌘B, ⌘I… on text selected in a cell.
    public func toggleTableCellMark(_ mark: InlineMark, at cell: TableCellPosition, range: Range<Int>) {
        editTable(cell.blockID, focus: cell, selecting: range) { $0[cell.row, cell.column] = $0[cell.row, cell.column].toggling(mark, in: range) }
    }

    /// Text pasted into a cell: Markdown or other formatting is kept, several
    /// paragraphs become lines of the cell. A pasted table instead fills the
    /// cells from this one on, adding rows and columns as needed.
    public func pasteIntoTableCell(_ paragraphs: [PastedParagraph], at cell: TableCellPosition, range: Range<Int>) {
        let tables = paragraphs.compactMap(\.table)
        if tables.count == 1, paragraphs.allSatisfy({ $0.table != nil || $0.content.isEmpty }) {
            let pasted = tables[0]
            editTable(cell.blockID, focus: cell) { table in
                for (r, values) in pasted.rows.enumerated() {
                    let row = cell.row + r
                    while table.rowCount <= row, table.rowCount < NoteTable.maxRows { table.insertRow(at: table.rowCount) }
                    guard row < table.rowCount else { break }
                    for (c, value) in values.enumerated() {
                        let column = cell.column + c
                        while table.columnCount <= column, table.columnCount < NoteTable.maxColumns { table.insertColumn(at: table.columnCount) }
                        guard column < table.columnCount else { break }
                        table[row, column] = value
                    }
                }
            }
            return
        }
        var inserted = RichText.empty
        for (index, paragraph) in paragraphs.enumerated() {
            let text = paragraph.table.map { RichText(plain: $0.plainText) } ?? paragraph.content
            inserted = index == 0 ? text : inserted + RichText(plain: "\n") + text
        }
        let end = range.lowerBound + inserted.utf16Length
        editTable(cell.blockID, focus: cell, selecting: end..<end) { $0[cell.row, cell.column] = $0[cell.row, cell.column].replacing(range, with: inserted) }
    }

    /// The cell a table command acts on: the given one, else the caret's.
    private func tableTarget(_ cell: TableCellPosition?) -> (TableCellPosition, NoteTable)? {
        guard let cell = cell ?? activeTableCell, let table = table(of: cell.blockID) else { return nil }
        return (cell, table)
    }

    public func insertTableRow(below: Bool, at cell: TableCellPosition? = nil) {
        guard let (cell, _) = tableTarget(cell) else { return }
        let row = below ? cell.row + 1 : cell.row
        editTable(cell.blockID, focus: TableCellPosition(blockID: cell.blockID, row: row, column: cell.column)) { $0.insertRow(at: row) }
    }

    public func insertTableColumn(right: Bool, at cell: TableCellPosition? = nil) {
        guard let (cell, _) = tableTarget(cell) else { return }
        let column = right ? cell.column + 1 : cell.column
        editTable(cell.blockID, focus: TableCellPosition(blockID: cell.blockID, row: cell.row, column: column)) { $0.insertColumn(at: column) }
    }

    /// Deleting the only row (or column) deletes the table.
    public func deleteTableRow(at cell: TableCellPosition? = nil) {
        guard let (cell, table) = tableTarget(cell) else { return }
        guard table.rowCount > 1 else { return deleteTable(cell.blockID) }
        editTable(cell.blockID, focus: TableCellPosition(blockID: cell.blockID, row: min(cell.row, table.rowCount - 2), column: cell.column)) {
            $0.removeRow(at: cell.row)
        }
    }

    public func deleteTableColumn(at cell: TableCellPosition? = nil) {
        guard let (cell, table) = tableTarget(cell) else { return }
        guard table.columnCount > 1 else { return deleteTable(cell.blockID) }
        editTable(cell.blockID, focus: TableCellPosition(blockID: cell.blockID, row: cell.row, column: min(cell.column, table.columnCount - 2))) {
            $0.removeColumn(at: cell.column)
        }
    }

    public func moveTableRow(by offset: Int, at cell: TableCellPosition? = nil) {
        guard let (cell, table) = tableTarget(cell) else { return }
        var moved = table
        guard moved.moveRow(cell.row, by: offset) else { return }
        editTable(cell.blockID, focus: TableCellPosition(blockID: cell.blockID, row: cell.row + offset, column: cell.column)) { $0 = moved }
    }

    public func moveTableColumn(by offset: Int, at cell: TableCellPosition? = nil) {
        guard let (cell, table) = tableTarget(cell) else { return }
        var moved = table
        guard moved.moveColumn(cell.column, by: offset) else { return }
        editTable(cell.blockID, focus: TableCellPosition(blockID: cell.blockID, row: cell.row, column: cell.column + offset)) { $0 = moved }
    }

    public func setTableAlignment(_ alignment: NoteTable.Alignment, at cell: TableCellPosition? = nil) {
        guard let (cell, _) = tableTarget(cell) else { return }
        editTable(cell.blockID, focus: cell) { $0.setAlignment(alignment, column: cell.column) }
    }

    public func toggleTableHeaderRow(at cell: TableCellPosition? = nil) {
        guard let (cell, _) = tableTarget(cell) else { return }
        editTable(cell.blockID, focus: cell) { $0.hasHeaderRow.toggle() }
    }

    /// Pictures added to a cell, after its others, above its text. Undoable.
    public func addTableCellImages(_ images: [NoteImage], at cell: TableCellPosition? = nil) {
        guard !images.isEmpty, let (cell, _) = tableTarget(cell) else { return }
        editTable(cell.blockID, focus: cell) { $0.addImages(images, row: cell.row, column: cell.column) }
    }

    /// One picture out of a cell. Undoable.
    public func removeTableCellImage(_ id: UUID, at cell: TableCellPosition? = nil) {
        guard let (cell, _) = tableTarget(cell) else { return }
        editTable(cell.blockID, focus: cell) { $0.removeImage(id, row: cell.row, column: cell.column) }
    }

    /// Every picture out of a cell, in one undo step.
    public func removeTableCellImages(at cell: TableCellPosition? = nil) {
        guard let (cell, _) = tableTarget(cell) else { return }
        editTable(cell.blockID, focus: cell) { $0.removeImages(row: cell.row, column: cell.column) }
    }

    /// "Add Images…" in a cell: asks for pictures (several at once), then adds them.
    public func chooseTableCellImages(at cell: TableCellPosition? = nil) {
        guard let picker = imagePicker, let (cell, _) = tableTarget(cell) else { return }
        Task { [weak self] in
            self?.addTableCellImages(await picker(), at: cell)
        }
    }

    /// Sorts the rows below the header by the caret's column.
    public func sortTable(ascending: Bool, at cell: TableCellPosition? = nil) {
        guard let (cell, _) = tableTarget(cell) else { return }
        editTable(cell.blockID, focus: cell) { $0.sortRows(byColumn: cell.column, ascending: ascending) }
    }

    /// The whole table, cells and caption. Undoable.
    public func deleteTable(_ id: UUID? = nil) {
        guard let id = id ?? activeTableCell?.blockID ?? activeBlockID, table(of: id) != nil else { return }
        deleteBlock(id) // undo puts the caret back in the cell
        leaveTableCell()
    }

    /// Deletes a block, e.g. a picture from its delete button. Undoable.
    public func deleteBlock(_ id: UUID) {
        expandedDetails.remove(id)
        if rangeSelection.map({ [$0.anchor.blockID, $0.focus.blockID].contains(id) }) == true { rangeSelection = nil }
        apply { BlockEditing.removing($0, blockID: id) }
    }

    private func finishMovingNestedRow(from id: UUID) {
        if index(of: id).map({ note.blocks[$0].detail.isEmpty }) == true { expandedDetails.remove(id) }
        rangeSelection = nil
        markChanged()
    }

    public func paste(_ paragraphs: [PastedParagraph], blockID: UUID, range: Range<Int>) {
        apply { try BlockEditing.paste($0, blockID: blockID, range: range, paragraphs: paragraphs) }
        nameLinks(in: paragraphs)
    }

    // MARK: Link names

    /// Pasted links still named after their address get their page's title
    /// once it arrives (see `LinkTitleFetching`). Not an undo step of its own:
    /// undoing the paste takes the link away, title and all.
    private func nameLinks(in paragraphs: [PastedParagraph]) {
        guard let linkTitles else { return }
        var asked = Set<URL>()
        for run in paragraphs.flatMap(\.content.runs) {
            guard let url = run.link, run.text == LinkNaming.readableName(for: url),
                  LinkNaming.mayFetchTitle(for: url), asked.insert(url).inserted else { continue }
            let name = run.text
            Task { [weak self] in
                guard let title = await linkTitles.title(for: url) else { return }
                self?.renameLinks(to: url, from: name, to: title)
            }
        }
    }

    /// Every link to `url` whose text is still `name` now reads `title`; the
    /// caret stays by the same character.
    func renameLinks(to url: URL, from name: String, to title: String) {
        guard name != title else { return }
        var changed = false
        for index in note.blocks.indices {
            for inDetail in [false, true] {
                let text = inDetail ? note.blocks[index].detail : note.blocks[index].content
                var shift = 0
                var offset = 0
                let caret = selection.flatMap { $0.blockID == note.blocks[index].id && $0.isDetail == inDetail ? $0.range : nil }
                let runs = text.runs.map { run -> TextRun in
                    defer { offset += run.text.utf16.count }
                    guard run.link == url, run.text == name else { return run }
                    var renamed = run
                    renamed.text = title
                    if let caret, offset + run.text.utf16.count <= caret.lowerBound {
                        shift += title.utf16.count - run.text.utf16.count
                    }
                    return renamed
                }
                guard runs != text.runs else { continue }
                changed = true
                if inDetail { note.blocks[index].detail = RichText(runs: runs) } else { note.blocks[index].content = RichText(runs: runs) }
                if let caret {
                    focus(note.blocks[index].id, offset: caret.lowerBound + shift, length: caret.count, scrollsIntoView: false, isDetail: inDetail)
                }
            }
        }
        if changed { markChanged() }
    }

    // MARK: Multi-block selection

    /// Selects from `anchor` to `focus`. A selection inside one block is left to
    /// that block's text view, so this clears instead.
    public func setRangeSelection(anchor: BlockPosition, focus: BlockPosition) {
        if !selectedRowIDs.isEmpty { selectedRowIDs = [] }
        let selection = BlockRangeSelection(anchor: anchor, focus: focus)
        guard anchor.blockID != focus.blockID, BlockEditing.ordered(selection, in: note) != nil else {
            clearRangeSelection()
            return
        }
        guard selection != rangeSelection else { return }
        rangeSelection = selection
        history.breakCoalescing()
        activeBlockID = focus.blockID
        if !hasTextSelection { hasTextSelection = true }
        refreshRangeSelectionMarks()
    }

    public func clearRangeSelection() {
        guard rangeSelection != nil else { return }
        rangeSelection = nil
        if let selection {
            activeBlockID = selection.blockID
            hasTextSelection = !selection.range.isEmpty
        } else {
            hasTextSelection = false
        }
    }

    /// A click on a row's grip: the whole row is selected (all its text, so the
    /// formatting bar acts on it). ⇧-click: every row from the one clicked
    /// before (or the caret's) to this one.
    public func selectRow(_ id: UUID, extending: Bool = false) {
        guard let index = index(of: id) else { return }
        if extending, let anchorID = rowAnchorID ?? rangeSelection?.anchor.blockID ?? activeBlockID,
           let anchor = self.index(of: anchorID), anchor != index {
            selectRows(note.blocks[min(anchor, index)...max(anchor, index)].map(\.id))
            return
        }
        rowAnchorID = id
        selectRows([id])
    }

    private func selectRows(_ ids: [UUID]) {
        guard let first = ids.first, let last = ids.last, let lastIndex = index(of: last) else { return }
        let end = note.blocks[lastIndex].content.utf16Length
        if ids.count == 1 {
            clearRangeSelection()
            focus(first, offset: 0, length: end, scrollsIntoView: false)
        } else {
            // No focus change: the text view losing it would end the selection.
            setRangeSelection(anchor: BlockPosition(blockID: first, offset: 0), focus: BlockPosition(blockID: last, offset: end))
        }
        selectedRowIDs = ids
    }

    /// Block `id`'s text lost the caret to something else: rows picked by
    /// their grip with it end (not rows just picked elsewhere).
    public func blockLostFocus(_ id: UUID) {
        guard selectedRowIDs.contains(id) else { return }
        if selectedRowIDs.count > 1 { clearRangeSelection() }
        selectedRowIDs = []
    }

    /// The rows a drag starting on `id` moves: every selected row (picked by
    /// their grips, or touched by a text selection across rows) when `id` is
    /// one of them, else `id` alone.
    public func dragGroup(for id: UUID) -> [UUID] {
        let selected = selectedRowIDs.count > 1 ? selectedRowIDs : rangeSegments.map(\.blockID)
        return selected.count > 1 && selected.contains(id) ? selected : [id]
    }

    /// ⌘A in a block that is already fully selected: the whole note.
    public func selectAllBlocks() {
        guard let first = note.blocks.first, let last = note.blocks.last, first.id != last.id else { return }
        setRangeSelection(anchor: BlockPosition(blockID: first.id, offset: 0),
                          focus: BlockPosition(blockID: last.id, offset: last.content.utf16Length))
    }

    /// The selected range in each block, top to bottom (empty without a multi-block selection).
    public var rangeSegments: [BlockSegment] {
        rangeSelection.map { BlockEditing.segments(of: $0, in: note) } ?? []
    }

    /// Copy: the selected paragraphs with their kinds.
    public var copiedRangeParagraphs: [PastedParagraph] {
        rangeSelection.map { BlockEditing.copiedParagraphs(note, selection: $0) } ?? []
    }

    /// Backspace / Delete / Cut.
    public func deleteRangeSelection() {
        guard let selection = rangeSelection else { return }
        rangeSelection = nil
        apply { try BlockEditing.deleteRange($0, selection: selection) }
    }

    /// Typing over the selection replaces it; Return (`"\n"`) also splits there.
    public func replaceRangeSelection(with text: String) {
        guard let selection = rangeSelection else { return }
        rangeSelection = nil
        apply { note in
            let deleted = try BlockEditing.deleteRange(note, selection: selection)
            if text == "\n" {
                return try BlockEditing.split(deleted.note, blockID: deleted.focusBlockID, atUTF16Offset: deleted.focusOffset)
            }
            // Typed text continues the formatting before the caret.
            let block = deleted.note.blocks.first { $0.id == deleted.focusBlockID }
            var run = block?.content.split(atUTF16Offset: deleted.focusOffset).head.runs.last ?? TextRun("")
            run.text = text
            run.link = nil
            let offset = deleted.focusOffset
            return try BlockEditing.paste(deleted.note, blockID: deleted.focusBlockID, range: offset..<offset,
                                          paragraphs: [PastedParagraph(content: RichText(runs: [run]))])
        }
    }

    /// Pasting over the selection replaces it.
    public func pasteOverRangeSelection(_ paragraphs: [PastedParagraph]) {
        guard let selection = rangeSelection else { return }
        rangeSelection = nil
        apply { note in
            let deleted = try BlockEditing.deleteRange(note, selection: selection)
            let offset = deleted.focusOffset
            return try BlockEditing.paste(deleted.note, blockID: deleted.focusBlockID, range: offset..<offset, paragraphs: paragraphs)
                ?? deleted
        }
        nameLinks(in: paragraphs)
    }

    private func toggleMarkInRangeSelection(_ mark: InlineMark) {
        let segments = rangeSegments.filter { !$0.range.isEmpty }
        guard !segments.isEmpty else { return }
        let allMarked = segments.allSatisfy { segment in
            note.blocks.first { $0.id == segment.blockID }?.content.commonMarks(in: segment.range).contains(mark) ?? false
        }
        transformRangeSelection { run in
            if allMarked { run.marks.remove(mark) } else { run.marks.insert(mark) }
        }
    }

    /// Applies `transform` to the selected runs of every covered block, as one undo step.
    private func transformRangeSelection(_ transform: (inout TextRun) -> Void) {
        var updated = note
        for segment in rangeSegments where !segment.range.isEmpty {
            guard let index = updated.blocks.firstIndex(where: { $0.id == segment.blockID }) else { continue }
            updated.blocks[index].content = updated.blocks[index].content.transformingRuns(in: segment.range, transform)
        }
        guard updated != note else { return }
        recordUndo(.structural)
        note = updated
        markChanged()
        refreshRangeSelectionMarks()
    }

    private func refreshRangeSelectionMarks() {
        let segments = rangeSegments.filter { !$0.range.isEmpty }
        let marks = segments.compactMap { segment in
            note.blocks.first { $0.id == segment.blockID }?.content.commonMarks(in: segment.range)
        }
        let common = marks.dropFirst().reduce(marks.first ?? []) { $0.intersection($1) }
        if selectionMarks != common { selectionMarks = common }
    }

    // MARK: Slash commands

    /// Called by the text view after each edit or caret move with the "/query"
    /// at the caret (if any) and where it is on screen.
    public func updateSlashToken(_ token: SlashTrigger.Token?, blockID: UUID, anchor: CGRect?) {
        guard let token else {
            if slashMenu?.blockID == blockID { slashMenu = nil }
            if dismissedSlash?.blockID == blockID { dismissedSlash = nil }
            return
        }
        if let dismissed = dismissedSlash, dismissed.blockID == blockID, dismissed.location == token.range.lowerBound {
            return
        }
        // "Remove tag" only makes sense on a tagged block.
        let isTagged = index(of: blockID).map { note.blocks[$0].tag != nil } ?? false
        let commands = SlashCommand.matches(token.query).filter { isTagged || $0.action != .removeTag }
        guard !commands.isEmpty else {
            slashMenu = nil
            return
        }
        let keepHighlight = slashMenu?.blockID == blockID && slashMenu?.query == token.query
        slashMenu = SlashMenuState(
            blockID: blockID, range: token.range, query: token.query, commands: commands,
            highlighted: keepHighlight ? min(slashMenu?.highlighted ?? 0, commands.count - 1) : 0,
            anchor: anchor ?? slashMenu?.anchor
        )
    }

    public var isSlashMenuOpen: Bool { slashMenu != nil }

    public func moveSlashHighlight(by delta: Int) {
        guard var menu = slashMenu, !menu.commands.isEmpty else { return }
        menu.highlighted = (menu.highlighted + delta + menu.commands.count) % menu.commands.count
        slashMenu = menu
    }

    /// The pointer moved over a command.
    public func highlightSlashCommand(at index: Int) {
        guard var menu = slashMenu, menu.commands.indices.contains(index), menu.highlighted != index else { return }
        menu.highlighted = index
        slashMenu = menu
    }

    /// Return/Tab in the menu, or a click on a command.
    public func applySlashCommand(_ command: SlashCommand? = nil) {
        guard let menu = slashMenu else { return }
        let chosen = command ?? menu.commands[menu.highlighted]
        slashMenu = nil
        runSlashCommand(chosen, blockID: menu.blockID, removing: menu.range)
    }

    /// "/name " typed in full: apply without the menu.
    public func applyCompletedSlashCommand(_ command: SlashCommand, blockID: UUID, removing range: Range<Int>) {
        slashMenu = nil
        runSlashCommand(command, blockID: blockID, removing: range)
    }

    private func runSlashCommand(_ command: SlashCommand, blockID: UUID, removing range: Range<Int>) {
        if command.action == .newPage {
            // "/page" goes and the new page comes: one undo step.
            guard let removed = try? BlockEditing.applySlashCommand(note, blockID: blockID, removing: range, action: .newPage) else { return }
            recordUndo(.structural)
            note = removed.note
            insertPageAfterCurrent()
            return
        }
        if command.action == .table {
            // "/table" goes and the table comes in its place (an empty line) or below: one undo step.
            guard let removed = try? BlockEditing.applySlashCommand(note, blockID: blockID, removing: range, action: .table),
                  let result = BlockEditing.insertTable(removed.note, .empty(), relativeTo: blockID, placeAfter: true) else { return }
            recordUndo(.structural)
            note = BlockEditing.normalizingRanks(result.note)
            markChanged()
            focusTableCell(TableCellPosition(blockID: result.focusBlockID, row: 0, column: 0), offset: 0)
            return
        }
        apply { try BlockEditing.applySlashCommand($0, blockID: blockID, removing: range, action: command.action) }
        if command.action == .customTag { requestTagPicker(blockID: blockID) }
        if command.action == .nestedText, let index = index(of: blockID) {
            focus(blockID, offset: note.blocks[index].detail.utf16Length, isDetail: true)
        }
        if command.action == .image { chooseImages(for: blockID) }
    }

    /// Esc: closes the menu and leaves the typed text as it is.
    public func dismissSlashMenu() {
        guard let menu = slashMenu else { return }
        dismissedSlash = (menu.blockID, menu.range.lowerBound)
        slashMenu = nil
    }

    // MARK: Undo

    public func undo() {
        guard let snapshot = history.undo(current: currentSnapshot()) else { return }
        restore(snapshot)
    }

    public func redo() {
        guard let snapshot = history.redo(current: currentSnapshot()) else { return }
        restore(snapshot)
    }

    // MARK: Focus

    public func focus(_ id: UUID, offset: Int, length: Int = 0, scrollsIntoView: Bool = true, isDetail: Bool = false) {
        if isDetail { expandedDetails.insert(id) }
        focusRequest = FocusRequest(blockID: id, offset: offset, length: length, scrollsIntoView: scrollsIntoView, isDetail: isDetail)
    }

    /// `scrollsIntoView: false` keeps the note scrolled to its top (title visible).
    public func focusFirstBlock(scrollsIntoView: Bool = true) {
        if let first = note.blocks.first { focus(first.id, offset: 0, scrollsIntoView: scrollsIntoView) }
    }

    /// The end of the last block, or of the last block of `column`.
    public func focusLastBlockEnd(column: Int? = nil) {
        let last = column.flatMap { column in note.blocks.last { $0.column == column } } ?? note.blocks.last
        if let last { focus(last.id, offset: .max) }
    }

    /// Moves the caret to the end of the previous block (into its nested text
    /// when that is shown). Returns false at the first block.
    @discardableResult
    public func focusPrevious(before id: UUID) -> Bool {
        guard let index = index(of: id), index > 0 else { return false }
        let previous = note.blocks[index - 1].id
        focus(previous, offset: .max, isDetail: expandedDetails.contains(previous))
        return true
    }

    /// Moves the caret to the start of the next block, or of this block's nested
    /// text when that is shown. Returns false at the end of the note.
    @discardableResult
    public func focusNext(after id: UUID, fromDetail: Bool = false) -> Bool {
        if !fromDetail, expandedDetails.contains(id), index(of: id) != nil {
            focus(id, offset: 0, isDetail: true)
            return true
        }
        guard let index = index(of: id), index + 1 < note.blocks.count else { return false }
        let next = note.blocks[index + 1]
        // Into a table: its first cell (its caption comes after its cells).
        if next.type == .table, next.table != nil {
            focusTableCell(TableCellPosition(blockID: next.id, row: 0, column: 0), offset: 0)
            return true
        }
        focus(next.id, offset: 0)
        return true
    }

    // MARK: Pages

    /// Every block of the note, the shown page's back on its own page number.
    public var allBlocks: [NoteBlock] {
        let shown = note.blocks.map { block in
            var block = block
            block.page = currentPage
            return block
        }
        return Note.ordered(otherPages + shown)
    }

    /// The whole note, every page included (for export and copying).
    public var fullNote: Note {
        var full = note
        full.blocks = allBlocks
        return full
    }

    /// Shows page `index` (from 0), keeping the one shown aside. Not an edit:
    /// nothing to undo, nothing to save.
    public func goToPage(_ index: Int) {
        let target = min(max(index, 0), pageCount - 1)
        guard target != currentPage else { return }
        showPage(target)
        focusFirstBlock(scrollsIntoView: false)
    }

    /// Adds an empty page after the one shown, and shows it.
    public func addPage() {
        guard pageCount <= NoteBlock.maxPage else { return }
        recordUndo(.structural)
        insertPageAfterCurrent()
    }

    private func insertPageAfterCurrent() {
        guard pageCount <= NoteBlock.maxPage else { return }
        let next = currentPage + 1
        for index in otherPages.indices where otherPages[index].page >= next { otherPages[index].page += 1 }
        pageCount += 1
        showPage(next)
        markChanged()
        focusFirstBlock()
    }

    /// Removes the page shown and everything on it (⌘Z brings it back), then
    /// shows the page before it. The only page of a note stays.
    public func deletePage() {
        guard pageCount > 1 else { return }
        recordUndo(.structural)
        let removed = currentPage
        clearPageState()
        var rest = otherPages
        for index in rest.indices where rest[index].page > removed { rest[index].page -= 1 }
        let shown = max(removed - 1, 0)
        turnsForward = false
        otherPages = rest.filter { $0.page != shown }
        currentPage = shown
        note.blocks = rest.filter { $0.page == shown }.map { block in
            var block = block
            block.page = 0
            return block
        }
        note = BlockEditing.ensuringEditableBlock(note)
        syncPageCount()
        markChanged()
        focusFirstBlock(scrollsIntoView: false)
    }

    /// Moves the page shown `offset` places (−1 earlier, +1 later), and keeps showing it.
    public func movePage(by offset: Int) {
        let target = currentPage + offset
        guard offset != 0, target >= 0, target < pageCount else { return }
        recordUndo(.structural)
        for index in otherPages.indices {
            let page = otherPages[index].page
            if offset > 0, page > currentPage, page <= target { otherPages[index].page -= 1 }
            if offset < 0, page >= target, page < currentPage { otherPages[index].page += 1 }
        }
        currentPage = target
        markChanged()
    }

    /// Moves rows to the end of another page (column one, as they were nested).
    public func moveBlocks(_ ids: [UUID], toPage page: Int) {
        let moving = note.blocks.filter { ids.contains($0.id) }
        guard page != currentPage, page >= 0, page < pageCount, !moving.isEmpty else { return }
        recordUndo(.structural)
        clearPageState()
        var rank = otherPages.filter { $0.page == page }.map(\.rank).max()
        for block in moving {
            var block = block
            let next = (try? Rank.between(rank, nil)) ?? Rank.initial
            rank = next
            block.rank = next
            block.page = page
            block.column = 0
            otherPages.append(block)
        }
        note.blocks.removeAll { ids.contains($0.id) }
        note = BlockEditing.ensuringEditableBlock(note)
        markChanged()
        focusFirstBlock(scrollsIntoView: false)
    }

    /// The rows a page move applies to: the rows picked by their grips, or the row with the caret.
    public func rowsForPageMove(_ id: UUID? = nil) -> [UUID] {
        if let id { return selectedRowIDs.contains(id) ? selectedRowIDs : [id] }
        if !selectedRowIDs.isEmpty { return selectedRowIDs }
        return activeBlockID.map { [$0] } ?? []
    }

    private func showPage(_ target: Int) {
        turnsForward = target > currentPage
        clearPageState()
        let shown = note.blocks.map { block in
            var block = block
            block.page = currentPage
            return block
        }
        let incoming = otherPages.filter { $0.page == target }.map { block in
            var block = block
            block.page = 0
            return block
        }
        otherPages = otherPages.filter { $0.page != target } + shown
        currentPage = target
        note.blocks = incoming
        note = BlockEditing.ensuringEditableBlock(note)
    }

    /// Selections, menus and carets belong to the page they're on.
    private func clearPageState() {
        rangeSelection = nil
        selectedRowIDs = []
        rowAnchorID = nil
        menuRowID = nil
        slashMenu = nil
        activeTableCell = nil
        cellSelection = nil
        selection = nil
        activeBlockID = nil
        hasTextSelection = false
        expandedDetails = []
    }

    private func syncPageCount() {
        let count = max(otherPages.map(\.page).max() ?? 0, currentPage) + 1
        if pageCount != count { pageCount = count }
    }

    // MARK: Whole note

    /// Puts back an earlier version of the note (its history): title, pages
    /// and all. One undo step; shows the first page.
    public func restoreVersion(title: String, blocks: [NoteBlock]) {
        recordUndo(.structural)
        clearPageState()
        showWholeNote(title: title, blocks: blocks, page: 0)
        markChanged()
        focusFirstBlock(scrollsIntoView: false)
    }

    /// Someone else's changes to a shared note, already merged with the ones
    /// made here: saved at once. The page shown stays, and so does the caret
    /// when its row is still there. ⌘Z can't undo other people's changes, so
    /// what came before them can't be undone either.
    public func applyChangesFromElsewhere(title: String, blocks: [NoteBlock]) {
        guard title != note.title || Note.ordered(blocks) != Note.ordered(allBlocks) else { return }
        let caretBlock = activeBlockID
        showWholeNote(title: title, blocks: blocks, page: currentPage)
        if let caretBlock, index(of: caretBlock) == nil, activeTableCell?.blockID != caretBlock {
            clearPageState()
        } else {
            rangeSelection = nil
            selectedRowIDs = selectedRowIDs.filter { index(of: $0) != nil }
            if let menuRowID, index(of: menuRowID) == nil { self.menuRowID = nil }
        }
        history = EditHistory()
        syncUndoState()
        markChanged()
        flush()
    }

    private func showWholeNote(title: String, blocks: [NoteBlock], page: Int) {
        let pages = Note.ordered(blocks).reduce(into: [Int: [NoteBlock]]()) { $0[$1.page, default: []].append($1) }
        let shown = min(page, max((pages.keys.max() ?? 0), 0))
        note.title = title
        otherPages = blocks.filter { $0.page != shown }
        currentPage = shown
        note.blocks = (pages[shown] ?? []).map { block in
            var block = block
            block.page = 0
            return block
        }
        note = BlockEditing.ensuringEditableBlock(note)
        syncPageCount()
    }

    // MARK: Saving

    /// Saves now if there are pending changes. Safe to call repeatedly.
    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard hasUnsavedChanges else { return }
        do {
            try repository.updateContent(id: note.id, title: note.title, blocks: allBlocks, updatedAt: note.updatedAt)
            hasUnsavedChanges = false
            saveError = nil
            onSaved(note.id)
        } catch {
            // Keep the working copy and the dirty flag; never pretend it saved.
            saveError = error.localizedDescription
            Log.persistence.error("Autosave failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Private

    private func index(of id: UUID) -> Int? {
        note.blocks.firstIndex { $0.id == id }
    }

    private func currentSnapshot() -> EditHistory.Snapshot {
        EditHistory.Snapshot(
            blocks: note.blocks,
            caret: cellSelection.map { EditHistory.Caret(blockID: $0.cell.blockID, offset: $0.range.lowerBound, cell: $0.cell) }
                ?? selection.map { EditHistory.Caret(blockID: $0.blockID, offset: $0.range.lowerBound, isDetail: $0.isDetail) },
            page: currentPage,
            otherPages: otherPages,
            title: note.title
        )
    }

    private func recordUndo(_ kind: EditHistory.Kind) {
        history.record(before: currentSnapshot(), kind: kind, at: now())
        syncUndoState()
    }

    private func syncUndoState() {
        if canUndo != history.canUndo { canUndo = history.canUndo }
        if canRedo != history.canRedo { canRedo = history.canRedo }
    }

    private func restore(_ snapshot: EditHistory.Snapshot) {
        rangeSelection = nil
        if snapshot.page != currentPage || snapshot.otherPages != otherPages {
            // Undoing a change on another page (or to the pages) shows that page.
            clearPageState()
            turnsForward = snapshot.page > currentPage
            otherPages = snapshot.otherPages
            currentPage = snapshot.page
        }
        note.blocks = snapshot.blocks
        if let title = snapshot.title { note.title = title }
        syncPageCount()
        markChanged()
        syncUndoState()
        if let caret = snapshot.caret, let cell = caret.cell, let table = table(of: cell.blockID) {
            focusTableCell(TableCellPosition(blockID: cell.blockID, row: min(cell.row, table.rowCount - 1),
                                             column: min(cell.column, table.columnCount - 1)), offset: caret.offset)
        } else if let caret = snapshot.caret, index(of: caret.blockID) != nil {
            focus(caret.blockID, offset: caret.offset, isDetail: caret.isDetail)
        } else {
            focusFirstBlock()
        }
    }

    /// Block + range for preset formatting: the selection, or the whole active
    /// block (or its whole nested text, when the caret is there).
    private func formattingTarget() -> (UUID, Range<Int>, inDetail: Bool)? {
        guard let selection, let index = index(of: selection.blockID) else { return nil }
        let text = selection.isDetail ? note.blocks[index].detail : note.blocks[index].content
        let range = selection.range.isEmpty ? 0..<text.utf16Length : selection.range
        return (selection.blockID, range, selection.isDetail)
    }

    private func transformContent(of id: UUID, inDetail: Bool = false, keepingSelection range: Range<Int>?, _ transform: (RichText) -> RichText) {
        guard let index = index(of: id) else { return }
        let current = inDetail ? note.blocks[index].detail : note.blocks[index].content
        let updated = transform(current)
        guard updated != current else { return }
        recordUndo(.structural)
        if inDetail { note.blocks[index].detail = updated } else { note.blocks[index].content = updated }
        markChanged()
        if let range { focus(id, offset: range.lowerBound, length: range.count, scrollsIntoView: false, isDetail: inDetail) }
        if inDetail {
            updateDetailSelection(blockID: id, range: range ?? 0..<0)
        } else {
            updateSelection(blockID: id, range: range ?? 0..<0)
        }
    }

    private func apply(_ operation: (Note) throws -> BlockEditing.Result?) {
        do {
            guard let result = try operation(note) else { return }
            // Only the caret moves (e.g. Backspace after a picture goes to its caption).
            guard result.note != note else { return focus(result.focusBlockID, offset: result.focusOffset) }
            recordUndo(.structural)
            note = BlockEditing.normalizingRanks(result.note)
            markChanged()
            focus(result.focusBlockID, offset: result.focusOffset)
        } catch {
            Log.app.error("Block operation failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Applies a block-level change and puts the caret back where it was.
    @discardableResult
    private func applyKeepingCaret(on id: UUID, _ operation: (Note) -> Note?) -> Bool {
        guard let updated = operation(note) else { return false }
        recordUndo(.structural)
        note = BlockEditing.normalizingRanks(updated)
        markChanged()
        let current = selection?.blockID == id ? selection : nil
        let range = current?.range ?? 0..<0
        focus(id, offset: range.lowerBound, length: range.count, isDetail: current?.isDetail ?? false)
        return true
    }

    private func markChanged() {
        note.updatedAt = now()
        hasUnsavedChanges = true
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let delay = autosaveDelay
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
}

private extension Array where Element: Equatable {
    /// The common element if all elements are equal; nil if empty or mixed.
    var allEqual: Element? {
        guard let first, allSatisfy({ $0 == first }) else { return nil }
        return first
    }
}
