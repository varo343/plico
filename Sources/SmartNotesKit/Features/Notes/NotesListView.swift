import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Middle column: header, search, sort menu, and the pinned/unpinned list.
/// Custom rows (not a system table) so selection, hover and drag match the
/// design language; keyboard: ↑/↓ select, Return edits, Delete trashes.
struct NotesListView: View {
    @Bindable var model: NotesModel
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var drag: NoteDrag?
    @State private var dropTarget: DropTarget?
    /// The drop moves the note into the other group: true pins it, false
    /// unpins it. Nil: it stays in its own group.
    @State private var dropPins: Bool?
    /// Over the "Drop to pin" zone that covers the search field while an
    /// unpinned note is dragged.
    @State private var overPinZone = false
    /// Where the rows are, for dragging. Not state: it changes on every layout
    /// (animations, resizing), and as state each change re-rendered the list.
    @State private var rowFrames = RowFrames()
    /// Markdown files dragged over the list (from Finder): dropping imports them.
    @State private var isFileTargeted = false

    private static let listSpace = "SmartNotes.noteList"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !model.hasAnyNotes {
                // First launch: Plico's logo welcomes you.
                VStack(spacing: SNSpacing.s) {
                    PlicoLogo(size: 92)
                    Text("Welcome to Plico").font(SNFont.section).foregroundStyle(SNColor.textPrimary)
                    Text("Write your first note: click the yellow + button or press ⌘N.")
                        .font(SNFont.secondary).foregroundStyle(SNColor.textSecondary)
                        .multilineTextAlignment(.center).frame(maxWidth: 260)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.groups.all.isEmpty {
                EmptyState(symbol: "magnifyingglass", tint: SNColor.borderSubtle, title: "No matches",
                           message: "Nothing in your notes contains “\(model.searchQuery)”. Trash isn't searched.") {
                    Button("Clear Search") { model.searchQuery = "" }
                        .buttonStyle(SNCapsuleButtonStyle())
                }
            } else {
                list
            }
        }
        // Header and rows share it, so a note dragged up onto the search field can pin.
        .coordinateSpace(name: Self.listSpace)
        .overlay(alignment: .topLeading) { crossGroupLine }
        .overlay { if isFileTargeted { fileDropHighlight } }
        .onDrop(of: [.fileURL], isTargeted: $isFileTargeted, perform: dropFiles)
        .snAnimation(SNMotion.hover, value: isFileTargeted)
        .onChange(of: model.searchFocusRequest) { searchFocused = true }
    }

    // MARK: Markdown files

    private var fileDropHighlight: some View {
        RoundedRectangle(cornerRadius: SNRadius.standard)
            .fill(SNColor.accentSun.opacity(0.35))
            .overlay(RoundedRectangle(cornerRadius: SNRadius.standard)
                .strokeBorder(SNColor.focusRing.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .overlay {
                Label { Text("Drop Markdown files to add them as notes") } icon: { MotionIcon(symbol: "doc.text", size: nil, onAppear: true) }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SNColor.focusRing)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(SNColor.card, in: Capsule())
            }
            .padding(SNSpacing.xs)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    /// Files from Finder: Markdown and text files become notes.
    private func dropFiles(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        let model = model
        Task { @MainActor in
            var urls: [URL] = []
            for provider in fileProviders {
                if let url = await Self.fileURL(from: provider) { urls.append(url) }
            }
            model.importMarkdownFiles(urls)
        }
        return true
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url?.isFileURL == true ? url : nil) }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: SNSpacing.xs) {
            if model.isChoosingNotes {
                selectionBar.transition(.opacity)
            } else {
                searchField.transition(.opacity)
            }
            if model.hasAnyNotes, model.isSearching || model.sortMode != .manual {
                Label {
                    Text(model.isSearching ? "Clear search to reorder" : "Sorted by \(model.sortMode.label.lowercased()) · drag to reorder")
                } icon: {
                    MotionIcon(symbol: model.isSearching ? "line.3.horizontal.decrease" : "arrow.up.arrow.down", size: nil)
                }
                    .snHoverPulseSource()
                    .font(.system(size: 11))
                    .foregroundStyle(SNColor.textSecondary)
                    .help(model.isSearching ? "Notes can't be reordered while searching"
                                            : "Dragging a note switches to Manual sort, starting from this order")
            }
        }
        .padding(.horizontal, SNSpacing.m)
        .padding(.bottom, SNSpacing.s)
        .overlay {
            if let drag, !drag.isPinned {
                PinDropZone(isActive: overPinZone)
                    .padding(.horizontal, SNSpacing.m)
                    .padding(.bottom, SNSpacing.s)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .snAnimation(SNMotion.hover, value: model.isChoosingNotes)
        .snAnimation(SNMotion.hover, value: drag.map { !$0.isPinned } ?? false)
        .snAnimation(SNMotion.hover, value: overPinZone)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.listSpace)) } action: { [rowFrames] frame in
            rowFrames.header = frame
        }
    }

    /// In place of the search field while notes are ticked.
    private var selectionBar: some View {
        let count = model.checkedNoteIDs.count
        let allShown = model.groups.all.allSatisfy { model.checkedNoteIDs.contains($0.id) }
        return HStack(spacing: SNSpacing.xxs) {
            Button { model.clearChecked() } label: { MotionIcon(symbol: "xmark", size: 10, weight: .bold) }
                .buttonStyle(SNIconButtonStyle(shape: .capsule, size: CGSize(width: 22, height: 22)))
                .hoverLabel("Cancel (Esc)")
                .accessibilityLabel("Cancel selection")
            Text("\(count) selected")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SNColor.textPrimary)
                .contentTransition(.numericText())
                .lineLimit(1)
            Spacer(minLength: SNSpacing.xxs)
            Button(allShown ? "Select None" : "Select All") { allShown ? model.clearChecked() : model.checkAllShown() }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SNColor.textSecondary)
                .padding(.horizontal, 6)
            Button { model.moveCheckedToTrash() } label: {
                HStack(spacing: 4) { MotionIcon(symbol: "trash", size: 11, weight: .semibold); Text("Delete") }
            }
            .buttonStyle(SNCapsuleButtonStyle(isDestructive: true))
            .hoverLabel(count == 1 ? "Move the note to Trash (⌫)" : "Move \(count) notes to Trash (⌫)")
        }
        .padding(.leading, 4)
        .padding(.trailing, 2)
        .frame(height: 30)
        .background(SNColor.card, in: RoundedRectangle(cornerRadius: SNRadius.small))
        .overlay(RoundedRectangle(cornerRadius: SNRadius.small).strokeBorder(SNColor.focusRing.opacity(0.45), lineWidth: 1))
        .snAnimation(SNMotion.hover, value: count)
    }

    private var searchField: some View {
        HStack(spacing: SNSpacing.xs) {
            MotionIcon(symbol: "magnifyingglass", size: 12, weight: .medium)
                .iconMotion(for: "magnifyingglass", on: searchFocused)
                .foregroundStyle(SNColor.textSecondary)
                .accessibilityHidden(true)
            TextField("Search notes", text: $model.searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searchFocused)
                .onExitCommand { model.searchQuery = ""; searchFocused = false }
                .onKeyPress(.downArrow) { listFocused = true; return .handled }
                .accessibilityLabel("Search notes")
            if !model.searchQuery.isEmpty {
                Button { model.searchQuery = "" } label: {
                    MotionIcon(symbol: "xmark.circle.fill", size: nil).foregroundStyle(SNColor.textSecondary)
                }
                .buttonStyle(SNIconButtonStyle(shape: .capsule, size: CGSize(width: 20, height: 20)))
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(SNColor.card, in: RoundedRectangle(cornerRadius: SNRadius.small))
        .overlay(
            RoundedRectangle(cornerRadius: SNRadius.small)
                .strokeBorder(searchFocused ? SNColor.focusRing.opacity(0.7) : SNColor.borderSubtle, lineWidth: searchFocused ? 1.5 : 1)
        )
    }

    // MARK: List

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !model.groups.pinned.isEmpty {
                        sectionHeader("Pinned", symbol: "pin.fill")
                        rows(model.groups.pinned)
                        sectionHeader("Notes", symbol: nil)
                    }
                    rows(model.groups.others)
                }
                // One hover highlight gliding between notes, hidden while dragging one.
                .glidingHover(isEnabled: drag == nil)
                .padding(.horizontal, SNSpacing.xs)
                .padding(.bottom, SNSpacing.l)
                .snAnimation(SNMotion.snappy, value: model.groups)
                // Rows slide out of the way as the drop position changes.
                .snAnimation(SNMotion.snappy, value: dropTarget)
                .snAnimation(SNMotion.hover, value: model.selectedNoteID)
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { model.selectAdjacent(-1); return .handled }
            .onKeyPress(.downArrow) { model.selectAdjacent(1); return .handled }
            .onKeyPress(.return) { model.editor?.focusLastBlockEnd(); return .handled }
            .onDeleteCommand {
                if model.isChoosingNotes { model.moveCheckedToTrash() } else if let id = model.selectedNoteID { model.moveToTrash(id) }
            }
            .onExitCommand { model.clearChecked() }
            .onChange(of: model.selectedNoteID) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
            }
            .accessibilityLabel("Notes list")
        }
    }

    private func sectionHeader(_ title: String, symbol: String?) -> some View {
        HStack(spacing: 4) {
            if let symbol { MotionIcon(symbol: symbol, size: 9, hover: true) }
            Text(title.uppercased()).tracking(0.6)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(SNColor.textSecondary)
        .padding(.horizontal, SNSpacing.xs)
        .padding(.top, SNSpacing.s)
        .padding(.bottom, 2)
        .accessibilityAddTraits(.isHeader)
    }

    private func rows(_ notes: [NoteSummary]) -> some View {
        ForEach(notes) { note in
            NoteListRow(
                note: note,
                isSelected: note.id == model.selectedNoteID,
                isListFocused: listFocused,
                isChecked: model.checkedNoteIDs.contains(note.id),
                isChoosing: model.isChoosingNotes,
                notes: model
            ) {
                // ⌘-click ticks too, like a list in the Finder.
                if model.isChoosingNotes || NSEvent.modifierFlags.contains(.command) {
                    model.toggleChecked(note.id)
                } else {
                    model.select(note.id)
                }
                listFocused = true
            }
            .equatable()
            .glidingHoverRow(note.id)
            .id(note.id)
            .contextMenu {
                Button(note.isPinned ? "Unpin" : "Pin") { model.togglePin(note.id) }
                Button("Duplicate") { model.duplicate(note.id) }
                Divider()
                Button("Move to Trash", role: .destructive) { model.moveToTrash(note.id) }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.listSpace)) } action: { [rowFrames] frame in
                rowFrames.frames[note.id] = frame
            }
            // The dragged row lifts and follows the pointer.
            // Always present, faded in and out, for the same reason as the selection card.
            .background {
                RoundedRectangle(cornerRadius: SNRadius.standard)
                    .fill(SNColor.card)
                    .shadow(color: .black.opacity(0.16), radius: 10, y: 5)
                    .opacity(drag?.noteID == note.id ? 1 : 0)
            }
            .scaleEffect(drag?.noteID == note.id ? 1.02 : 1)
            .offset(y: drag?.noteID == note.id ? (drag?.offset ?? 0) : previewShift(of: note.id, in: notes))
            // The dragged row tracks the pointer exactly; only the others animate.
            .transaction { if drag?.noteID == note.id { $0.animation = nil } }
            .zIndex(drag?.noteID == note.id ? 1 : 0)
            // Simultaneous, so a plain click still selects the note. A system drag
            // (.onDrag) never started here: the row's Button swallowed the mouse.
            .simultaneousGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.listSpace))
                    .onChanged { dragChanged(note.id, $0) }
                    .onEnded { _ in dragEnded(note.id) },
                including: model.canReorder ? .all : .subviews
            )
            .help(model.canReorder ? "" : "Clear the search to reorder or pin notes by dragging")
        }
    }

    // MARK: Drag to reorder

    /// How far a row slides to make room for the dragged note (live preview).
    private func previewShift(of id: UUID, in group: [NoteSummary]) -> CGFloat {
        // Into the other group, a line shows where it lands instead.
        guard let drag, dropPins == nil, let height = rowFrames.frames[drag.noteID]?.height else { return 0 }
        let target = dropTarget.map { DropResolver.Target(id: $0.itemID, placeAfter: $0.placeAfter) }
        return DropResolver.previewOffset(of: id, order: group.map(\.id), dragged: drag.noteID, target: target, gap: height + 2)
    }

    /// Within its group, the rows make room. Dragged across the line between
    /// Pinned and Notes, it lands in the other group (pinned or unpinned); up
    /// onto the search field, an unpinned note is pinned.
    private func dragChanged(_ id: UUID, _ value: DragGesture.Value) {
        let pinned = model.groups.pinned, others = model.groups.others
        let isPinned = pinned.contains { $0.id == id }
        if drag?.noteID != id {
            drag = NoteDrag(noteID: id, isPinned: isPinned, startY: value.startLocation.y, currentY: value.location.y)
            NSCursor.closedHand.push()
        } else {
            drag?.currentY = value.location.y
        }
        let y = value.location.y
        let pins = !isPinned && y < rowFrames.header.maxY
        if pins != overPinZone { overPinZone = pins }
        guard !pins else {
            dropTarget = nil
            dropPins = nil
            return
        }
        let intoPinned: Bool
        if let lastPinned = pinned.last.flatMap({ rowFrames.frames[$0.id] }),
           let firstOther = others.first.flatMap({ rowFrames.frames[$0.id] }) {
            intoPinned = y < (lastPinned.maxY + firstOther.minY) / 2
        } else {
            intoPinned = isPinned // only one group: nothing to cross into
        }
        let group = intoPinned ? pinned : others
        let frames = group.compactMap { note in rowFrames.frames[note.id].map { (id: note.id, frame: $0) } }
        let target = intoPinned == isPinned
            ? DropResolver.target(pointerY: y, frames: frames, dragged: id)
            : DropResolver.insertion(pointerY: y, frames: frames)
        let newPins: Bool? = intoPinned == isPinned ? nil : intoPinned
        if newPins != dropPins { dropPins = newPins }
        let newTarget = target.map { DropTarget(itemID: $0.id, placeAfter: $0.placeAfter) }
        if newTarget != dropTarget { dropTarget = newTarget }
    }

    private func dragEnded(_ id: UUID) {
        if overPinZone {
            model.moveNote(id, pinned: true, relativeTo: model.groups.pinned.first?.id, placeAfter: false)
        } else if let target = dropTarget {
            if let pins = dropPins {
                model.moveNote(id, pinned: pins, relativeTo: target.itemID, placeAfter: target.placeAfter)
            } else {
                model.moveNote(id, relativeTo: target.itemID, placeAfter: target.placeAfter)
            }
        }
        if drag != nil { NSCursor.pop() }
        drag = nil
        dropTarget = nil
        dropPins = nil
        overPinZone = false
    }

    /// Where a note dragged into the other group lands.
    @ViewBuilder private var crossGroupLine: some View {
        if dropPins != nil, let target = dropTarget, let frame = rowFrames.frames[target.itemID] {
            Capsule()
                .fill(SNColor.focusRing)
                .frame(width: max(frame.width - 2 * SNSpacing.xs, 40), height: 2)
                .offset(x: frame.minX + SNSpacing.xs, y: (target.placeAfter ? frame.maxY + 1 : frame.minY - 1) - 1)
                .allowsHitTesting(false)
        }
    }
}

/// Covers the search field while an unpinned note is dragged: drop it there to pin it.
private struct PinDropZone: View {
    let isActive: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SNRadius.small)
        Label { Text(isActive ? "Release to pin" : "Drop here to pin") } icon: { Image(systemName: "pin.fill").iconMotion(for: "pin.fill", on: isActive) }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(isActive ? SNColor.focusRing : SNColor.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isActive ? SNColor.accentSun : SNColor.card, in: shape)
            .overlay(shape.strokeBorder(isActive ? SNColor.focusRing.opacity(0.6) : SNColor.borderSubtle,
                                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .scaleEffect(isActive ? 1.02 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The note being dragged and how far the pointer has moved.
private struct NoteDrag: Equatable {
    var noteID: UUID
    var isPinned: Bool
    var startY: CGFloat
    var currentY: CGFloat
    var offset: CGFloat { currentY - startY }
}

private final class RowFrames {
    var frames: [UUID: CGRect] = [:]
    /// The search field and its padding, in the list's space.
    var header: CGRect = .zero
}

struct NoteListRow: View, @MainActor Equatable {
    let note: NoteSummary
    var isSelected = false
    var isListFocused = false
    /// Ticked, to act on several notes at once.
    var isChecked = false
    /// Some notes are ticked: every row shows its box.
    var isChoosing = false
    /// Enables the hover "⋯" menu (Pin, Duplicate, Move to Trash) and the box.
    var notes: NotesModel?
    var today: LocalDay = .today()
    var action: () -> Void = {}
    @State private var isHovered = false
    @State private var isMenuOpen = false

    private var showsActions: Bool { notes != nil && !isChoosing && (isHovered || isMenuOpen) }
    private var showsCheckbox: Bool { notes != nil && (isHovered || isChoosing) }
    private static let checkboxRoom: CGFloat = 24

    /// Rows re-render only when their own note or state changes (the action
    /// always selects this row's note).
    static func == (lhs: NoteListRow, rhs: NoteListRow) -> Bool {
        lhs.note == rhs.note && lhs.isSelected == rhs.isSelected && lhs.isListFocused == rhs.isListFocused
            && lhs.isChecked == rhs.isChecked && lhs.isChoosing == rhs.isChoosing
            && lhs.notes === rhs.notes && lhs.today == rhs.today
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            rowButton
            if let notes {
                checkbox(notes)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                    .padding(.leading, 5)
                    .opacity(showsCheckbox ? 1 : 0)
                    .allowsHitTesting(showsCheckbox)
            }
            if let notes {
                NoteActionsMenu(notes: notes, noteID: note.id, onOpenChange: { isMenuOpen = $0 })
                    .padding(.top, 6)
                    .padding(.trailing, 6)
                    .opacity(showsActions ? 1 : 0)
                    .allowsHitTesting(showsActions)
            }
        }
        .onHover { isHovered = $0 }
        .snAnimation(SNMotion.hover, value: showsActions)
        .snAnimation(SNMotion.hover, value: showsCheckbox)
    }

    private func checkbox(_ notes: NotesModel) -> some View {
        Button { notes.toggleChecked(note.id) } label: {
            MotionIcon(symbol: isChecked ? "checkmark.square.fill" : "square", size: 14)
                .foregroundStyle(isChecked ? SNColor.focusRing : SNColor.textSecondary)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: isChecked)
        }
        .buttonStyle(SNIconButtonStyle(shape: .rounded(5), size: CGSize(width: 22, height: 22)))
        .hoverLabel(isChecked ? "Deselect" : "Select")
        .accessibilityLabel(isChecked ? "Deselect \(note.displayTitle)" : "Select \(note.displayTitle)")
    }

    private var rowButton: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: SNSpacing.xxs) {
                    Text(note.displayTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SNColor.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if note.isPinned {
                        MotionIcon(symbol: "pin.fill", size: 9, onAppear: true)
                            .foregroundStyle(SNColor.textSecondary)
                            .opacity(showsActions ? 0 : 1) // the ⋯ takes its place on hover
                            .accessibilityLabel("Pinned")
                    }
                    Spacer().frame(width: showsActions ? 24 : 0) // room for the ⋯
                }
                Text(note.preview.isEmpty ? "No additional text" : note.preview)
                    .font(.system(size: 12.5))
                    .foregroundStyle(SNColor.textSecondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                FlowLayout(spacing: 8) {
                    Text(note.updatedAt, format: .relative(presentation: .named))
                        .font(.system(size: 11))
                        .foregroundStyle(SNColor.textSecondary)
                    PriorityBadge(note.priority, size: .small)
                    if let due = note.dueDate { DateMetadataChip(.due, day: due, today: today, size: .small) }
                    if let planned = note.plannedDate { DateMetadataChip(.planned, day: planned, today: today, size: .small) }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, SNSpacing.s)
            .padding(.leading, showsCheckbox ? Self.checkboxRoom - 6 : 0) // room for the box
            .padding(.vertical, 10)
            .background { rowBackground }
            .contentShape(RoundedRectangle(cornerRadius: SNRadius.standard))
        }
        .buttonStyle(RowPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Always in place; only its opacity follows the state. A selection card
    /// inserted and removed with a transition could be left behind in the lazy
    /// list (two rows looking selected) when the list reloaded mid-animation.
    private var rowBackground: some View {
        let shape = RoundedRectangle(cornerRadius: SNRadius.standard)
        // The hover highlight is the list's, gliding between rows (NotesListView).
        return ZStack {
            shape.fill(SNColor.card)
                .overlay(shape.strokeBorder(isListFocused ? SNColor.focusRing.opacity(0.6) : SNColor.borderSubtle, lineWidth: 1))
                .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
                .opacity(isSelected && !isChoosing ? 1 : 0)
            // Ticked: a soft wash, so the choice reads across the list.
            shape.fill(SNColor.accentSun.opacity(0.55))
                .opacity(isChecked ? 1 : 0)
        }
    }
}

/// Rows press in slightly when clicked.
private struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.snPressEffect(configuration.isPressed, scale: 0.985)
    }
}

/// Sort dropdown shown next to the section switcher while in Notes.
struct NotesSortMenu: View {
    @Bindable var model: NotesModel

    var body: some View {
        SNDropdown(minWidth: 190, showsChevron: false) {
            [.header("Sort by")] + NoteSortMode.allCases.map { mode in
                .item(SNMenuItem(title: mode.label, icon: mode.symbol, isChecked: model.sortMode == mode) { model.sortMode = mode })
            }
        } label: {
            MotionIcon(symbol: "arrow.up.arrow.down", size: 12, weight: .semibold)
        }
        .foregroundStyle(SNColor.textPrimary)
        .hoverLabel("Sort: \(model.sortMode.label)")
        .accessibilityLabel("Sort notes, currently \(model.sortMode.label)")
    }
}
