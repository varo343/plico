import SwiftUI

/// Sections of the app, switched from the list column header. Settings is
/// a sheet, opened from the bottom of the list column (⌘,). No Archive, no Today (Dec 23).
public enum SidebarDestination: String, CaseIterable, Identifiable, Hashable, Sendable {
    case notes, mentions, trash

    /// The sections in the switcher (⌘1–⌘3).
    public static let primary: [SidebarDestination] = [.notes, .mentions, .trash]

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .notes: "Notes"
        case .mentions: "Mentions"
        case .trash: "Trash"
        }
    }

    public var symbol: String {
        switch self {
        case .notes: "note.text"
        case .mentions: "envelope"
        case .trash: "trash"
        }
    }

    /// Destinations where creating a note is appropriate (shows the FAB).
    var allowsCreation: Bool { self == .notes }
    /// Destinations whose detail column edits the selected note.
    var showsEditor: Bool { self == .notes }
}

/// Layout: list column (with section switcher) · note card.
public struct RootView: View {
    @Bindable private var app: AppModel

    public init(app: AppModel) {
        self.app = app
    }

    public var body: some View {
        GeometryReader { proxy in
            let listWidth = effectiveListWidth(windowWidth: proxy.size.width)
            HStack(spacing: 0) {
                if app.isListVisible {
                    listColumn
                        .frame(width: listWidth)
                        .overlay(alignment: .trailing) { ColumnResizeHandle(width: $storedListWidth, current: listWidth) }
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                noteCard
                    .padding(.vertical, Self.cardMargin)
                    .padding(.trailing, Self.cardMargin)
                    .padding(.leading, app.isListVisible ? 0 : Self.cardMargin)
                    .padding(.top, app.isListVisible ? 0 : Self.trafficLightsHeight)
            }
        }
        // Showing/hiding the list: the column slides and the note card grows smoothly.
        .snAnimation(.spring(response: 0.4, dampingFraction: 0.86), value: app.isListVisible)
        .background(SNColor.sidebar)
        .ignoresSafeArea(.container, edges: .top) // content runs under the hidden title bar
        .overlay(alignment: .bottomTrailing) {
            if app.destination.allowsCreation {
                OrganicNewNoteButton { app.createNote() }
                    .padding(SNSpacing.l)
            }
        }
        .overlay(alignment: .bottom) {
            if let trashed = app.notes.recentlyTrashed {
                UndoTrashBanner(title: trashed.displayTitle, count: app.notes.recentlyTrashedIDs.count,
                                undo: app.notes.undoTrash, dismiss: app.notes.dismissUndo)
                    .padding(.bottom, SNSpacing.l)
                    .id(trashed.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .snAnimation(SNMotion.snappy, value: app.notes.recentlyTrashed?.id)
        .frame(minWidth: 760, minHeight: 520)
        .tint(SNColor.focusRing)
        .sheet(isPresented: $app.isSettingsOpen) { SettingsSheet(app: app) }
        .sheet(item: Binding(get: { app.noteSheet }, set: { app.noteSheet = $0 })) { sheet in
            switch sheet {
            case .history(let id): VersionHistorySheet(app: app, noteID: id)
            case .info(let id): NoteInfoSheet(app: app, noteID: id)
            }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { app.notes.errorMessage != nil },
            set: { if !$0 { app.notes.errorMessage = nil } }
        )) {
            Button("OK") { app.notes.errorMessage = nil }
        } message: {
            Text(app.notes.errorMessage ?? "")
        }
    }

    // MARK: Layout

    private static let cardMargin: CGFloat = 8
    /// Keeps the bottom bar centred and clear of the New Note button on either side.
    private static let bottomBarInset: CGFloat = 84
    /// Space kept clear for the window's traffic-light buttons.
    private static let trafficLightsHeight: CGFloat = 36
    private static let minimumCardWidth: CGFloat = 400
    @AppStorage("SmartNotes.listColumnWidth") private var storedListWidth: Double = 320

    /// The list never squeezes the note below a readable width.
    private func effectiveListWidth(windowWidth: CGFloat) -> CGFloat {
        let available = windowWidth - Self.minimumCardWidth - Self.cardMargin * 2
        return max(ColumnResizeHandle.minWidth, min(CGFloat(storedListWidth), available))
    }

    private var listColumn: some View {
        VStack(spacing: 0) {
            // Clear of the traffic lights; the switcher sits where the section title used to be.
            Color.clear.frame(height: Self.trafficLightsHeight)
            HStack(spacing: SNSpacing.xs) {
                SectionSwitcher(selection: $app.destination, badged: app.outlook.hasNews && app.destination != .mentions ? [.mentions] : [])
                Spacer(minLength: 0)
                sectionAccessory
            }
            .padding(.horizontal, SNSpacing.m)
            .padding(.bottom, SNSpacing.s)
            .zIndex(1)
            content
                .id(app.destination)
                .transition(.opacity.combined(with: .offset(y: 6)))
            SettingsFooter(app: app)
        }
        .snAnimation(SNMotion.snappy, value: app.destination)
        // Looking at Mentions clears the dot, and so does anything arriving while you look.
        .onChange(of: app.destination) { if app.destination == .mentions { app.outlook.markNoticed() } }
        .onChange(of: app.outlook.hasNews) { if app.destination == .mentions { app.outlook.markNoticed() } }
        .onAppear { if app.destination == .mentions { app.outlook.markNoticed() } }
    }

    /// The Linear-style card that holds the note (or the section's detail).
    private var noteCard: some View {
        VStack(spacing: 0) {
            NoteCardTopBar(app: app)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
        }
        // The formatting bar floats at the bottom of the note, clear of the New Note button.
        .overlay(alignment: .bottom) {
            NoteCardBottomBar(editor: app.destination.showsEditor ? app.notes.editor : nil)
                .padding(.horizontal, Self.bottomBarInset)
                .padding(.bottom, SNSpacing.m)
        }
        .snAnimation(.easeOut(duration: 0.16), value: app.notes.selectedNoteID)
        .snAnimation(.easeOut(duration: 0.16), value: app.destination)
        .clipShape(RoundedRectangle(cornerRadius: SNRadius.standard))
        .overlay(RoundedRectangle(cornerRadius: SNRadius.standard).strokeBorder(SNColor.borderSubtle, lineWidth: 1))
        // The shadow belongs to the card's shape only: on the whole card it
        // was redrawn from all the note's content on every frame.
        .background {
            RoundedRectangle(cornerRadius: SNRadius.standard)
                .fill(SNColor.card)
                .shadow(color: .black.opacity(0.04), radius: 2, y: 1)
        }
    }

    /// Section-specific controls next to the switcher.
    @ViewBuilder
    private var sectionAccessory: some View {
        switch app.destination {
        case .notes: NotesSortMenu(model: app.notes)
        case .mentions: MentionsHeaderControls(outlook: app.outlook, workItems: app.workItems)
        default: EmptyView()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch app.destination {
        case .notes:
            NotesListView(model: app.notes)
        case .trash:
            TrashView(model: app.notes)
        case .mentions:
            MentionsView(outlook: app.outlook,
                         openSettings: { app.openSettings(integration: .outlook) },
                         openAzureDevOps: { app.openSettings(integration: .azureDevOps) })
        }
    }

    @ViewBuilder
    private var detail: some View {
        if app.destination.showsEditor, let editor = app.notes.editor {
            NoteEditorView(model: editor, notes: app.notes, defaults: app.settings.editorDefaults)
                .id(editor.note.id)
        } else {
            Group {
                switch app.destination {
                case .trash:
                    EmptyState(symbol: "arrow.uturn.backward", tint: SNColor.borderSubtle, title: "Restore a note to edit it", message: "")
                case .mentions:
                    MentionDetailView(outlook: app.outlook, hasNote: { app.noteID(forMention: $0) != nil }) { app.createNote(fromMention: $0) }
                default:
                    if app.notes.hasAnyNotes {
                        EmptyState(symbol: "note.text", tint: SNColor.borderSubtle, title: "No note selected", message: "Select a note or press ⌘N.")
                    } else {
                        Color.clear // first launch: the list's "Write your first note" is the one call to action
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Bottom of the note card: the formatting bar (on selection or via "Aa"),
/// or a table's tools while one of its cells has the caret. Menus and hover
/// labels open upwards from here.
private struct NoteCardBottomBar: View {
    let editor: NoteEditorModel?

    var body: some View {
        let showsFormatting = editor?.showsFormatting ?? false
        ZStack {
            // A table cell with the caret: the table's tools (the formatting
            // bar comes back while text in the cell is selected).
            if let editor, let cell = editor.activeTableCell, !editor.hasTextSelection, let table = editor.table(of: cell.blockID) {
                TableToolbar(table: table, cell: cell, model: editor)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let editor, showsFormatting {
                NoteEditorToolbar(model: editor)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .shadow(color: .black.opacity(0.1), radius: 10, y: 3)
        .environment(\.snPopsUp, true)
        .snAnimation(SNMotion.snappy, value: showsFormatting)
        .snAnimation(SNMotion.snappy, value: editor?.activeTableCell == nil)
    }
}

/// Bottom left of the list column: Settings (⌘,), in a sheet.
private struct SettingsFooter: View {
    let app: AppModel

    var body: some View {
        let isOpen = app.isSettingsOpen
        HStack {
            Button { app.openSettings() } label: {
                HStack(spacing: 7) {
                    SymbolGlyph(symbol: isOpen ? "gearshape.fill" : "gearshape", trigger: isOpen)
                        .font(.system(size: 13, weight: isOpen ? .semibold : .regular))
                    Text("Settings").font(.system(size: 12.5, weight: .semibold))
                }
                .padding(.horizontal, 10)
            }
            .buttonStyle(SNIconButtonStyle(isActive: isOpen, shape: .capsule, size: CGSize(width: 0, height: 28)))
            .foregroundStyle(isOpen ? SNColor.textPrimary : SNColor.textSecondary)
            .hoverLabel("Settings  ⌘,", edge: .top)
            .accessibilityLabel("Settings")
            Spacer()
        }
        .padding(.horizontal, SNSpacing.s)
        .padding(.vertical, SNSpacing.s)
    }
}

/// Top of the note card: list toggle, the page switcher (a note with several
/// pages), the formatting toggle and the note's actions. Fixed height, so
/// text never jumps.
private struct NoteCardTopBar: View {
    let app: AppModel

    private var editor: NoteEditorModel? {
        app.destination.showsEditor ? app.notes.editor : nil
    }

    var body: some View {
        HStack(spacing: SNSpacing.xs) {
            Button { app.isListVisible.toggle() } label: {
                MotionIcon(symbol: "sidebar.left")
            }
            .buttonStyle(SNIconButtonStyle(isActive: !app.isListVisible))
            .foregroundStyle(SNColor.textSecondary)
            .hoverLabel(app.isListVisible ? "Hide list  ⌃⌘S" : "Show list  ⌃⌘S")
            .accessibilityLabel(app.isListVisible ? "Hide list" : "Show list")

            Spacer(minLength: SNSpacing.xs)
            if let editor, editor.pageCount > 1 {
                PageSwitcher(editor: editor)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
            Spacer(minLength: SNSpacing.xs)

            if let editor {
                PresenceStack(cloud: app.cloud, noteID: editor.note.id, pageCount: editor.pageCount)
                ShareNoteButton(app: app, noteID: editor.note.id)
                    .padding(.trailing, 2)
                Button { editor.showsFormattingBar.toggle() } label: {
                    Text("Aa").font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(SNIconButtonStyle(isActive: editor.showsFormattingBar, size: CGSize(width: 30, height: 26)))
                .foregroundStyle(SNColor.textPrimary)
                .hoverLabel(editor.showsFormattingBar ? "Hide formatting" : "Show formatting")
                .accessibilityLabel("Formatting controls")
                .accessibilityValue(editor.showsFormattingBar ? "Shown" : "Hidden")
                NoteActionsMenu(notes: app.notes, noteID: editor.note.id, editor: editor,
                                showHistory: { app.showHistory() }, showInfo: { app.showInfo() })
            }
        }
        .padding(.horizontal, SNSpacing.xs)
        .frame(height: 44)
        .snAnimation(SNMotion.snappy, value: (editor?.pageCount ?? 1) > 1)
        // The others in a shared note see which page this Mac is on.
        .onChange(of: editor?.currentPage ?? 0) { _, page in app.cloud.pageShown(page) }
    }
}

/// "‹ 2 / 5 ›": turns the pages of a note kept as a book. The count opens
/// the pages, to jump to one, add, move or delete one.
private struct PageSwitcher: View {
    let editor: NoteEditorModel

    var body: some View {
        let page = editor.currentPage, count = editor.pageCount
        HStack(spacing: 2) {
            Button { editor.goToPage(page - 1) } label: { MotionIcon(symbol: "chevron.left", size: 11, weight: .semibold) }
                .buttonStyle(SNIconButtonStyle(shape: .capsule))
                .disabled(page == 0)
                .hoverLabel("Previous page  ⌥⌘←")
                .accessibilityLabel("Previous page")
            SNDropdown(minWidth: 200, shape: .capsule, showsChevron: false, labelPadding: 8) {
                entries(page: page, count: count)
            } label: {
                Text("\(page + 1) / \(count)")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText(value: Double(page)))
            }
            .hoverLabel("Pages")
            .accessibilityLabel("Page \(page + 1) of \(count)")
            Button { editor.goToPage(page + 1) } label: { MotionIcon(symbol: "chevron.right", size: 11, weight: .semibold) }
                .buttonStyle(SNIconButtonStyle(shape: .capsule))
                .disabled(page == count - 1)
                .hoverLabel("Next page  ⌥⌘→")
                .accessibilityLabel("Next page")
        }
        .foregroundStyle(SNColor.textPrimary)
        .snAnimation(SNMotion.snappy, value: page)
    }

    private func entries(page: Int, count: Int) -> [SNMenuEntry] {
        var entries: [SNMenuEntry] = [.header("Pages")]
        // Long books list the pages around the one shown.
        let first = max(0, min(page - 4, count - 9))
        for index in first..<min(count, first + 9) {
            entries.append(.item(SNMenuItem(title: "Page \(index + 1)", isChecked: index == page) { editor.goToPage(index) }))
        }
        entries.append(.divider())
        entries.append(.item(SNMenuItem(title: "New Page", icon: "doc.badge.plus", shortcut: "⇧⌘N") { editor.addPage() }))
        if page > 0 {
            entries.append(.item(SNMenuItem(title: "Move Page Earlier", icon: "arrow.left") { editor.movePage(by: -1) }))
        }
        if page < count - 1 {
            entries.append(.item(SNMenuItem(title: "Move Page Later", icon: "arrow.right") { editor.movePage(by: 1) }))
        }
        entries.append(.divider())
        entries.append(.item(SNMenuItem(title: "Delete Page", icon: "trash", isDestructive: true) { editor.deletePage() }))
        return entries
    }
}

/// "⋯" menu with Pin, Duplicate and Move to Trash (note card and list rows).
struct NoteActionsMenu: View {
    let notes: NotesModel
    let noteID: UUID
    /// The open note's editor (the note card's menu): offers a new page.
    var editor: NoteEditorModel?
    /// The note card's menu also opens the note's history and info.
    var showHistory: (() -> Void)?
    var showInfo: (() -> Void)?
    var onOpenChange: (Bool) -> Void = { _ in }

    var body: some View {
        let isPinned = notes.isPinned(noteID)
        SNDropdown(minWidth: 190, showsChevron: false, onOpenChange: onOpenChange) {
            [
                .item(SNMenuItem(title: isPinned ? "Unpin" : "Pin", icon: isPinned ? "pin.slash" : "pin", shortcut: "⇧⌘P") { notes.togglePin(noteID) }),
                .item(SNMenuItem(title: "Duplicate", icon: "plus.square.on.square", shortcut: "⌘D") { notes.duplicate(noteID) }),
            ] + (editor.map { editor in
                [.item(SNMenuItem(title: "New Page", icon: "doc.badge.plus", shortcut: "⇧⌘N") { editor.addPage() })]
            } ?? []) + (showHistory.map { show in
                [.divider(), .item(SNMenuItem(title: "Version History…", icon: "clock.arrow.circlepath", shortcut: "⌥⌘Y", action: show))]
            } ?? []) + (showInfo.map { show in
                [.item(SNMenuItem(title: "Note Info", icon: "info.circle", shortcut: "⌥⌘I", action: show))]
            } ?? []) + [
                .divider(),
                .item(SNMenuItem(title: "Move to Trash", icon: "trash", isDestructive: true, shortcut: "⌘⌫") { notes.moveToTrash(noteID) }),
            ]
        } label: {
            MotionIcon(symbol: "ellipsis", size: 13, weight: .semibold)
        }
        .foregroundStyle(SNColor.textPrimary)
        .hoverLabel("Note actions")
        .accessibilityLabel("Note actions")
    }
}

private struct UndoTrashBanner: View {
    let title: String
    var count = 1
    let undo: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: SNSpacing.s) {
            Text(count > 1 ? "Moved \(count) notes to Trash" : "Moved “\(title)” to Trash").lineLimit(1)
            Button("Undo", action: undo)
                .keyboardShortcut("z", modifiers: [.command, .option])
                .buttonStyle(SNCapsuleButtonStyle())
            Button { dismiss() } label: { MotionIcon(symbol: "xmark", size: 10, weight: .bold) }
                .buttonStyle(SNIconButtonStyle(shape: .capsule, size: CGSize(width: 22, height: 22)))
                .accessibilityLabel("Dismiss")
        }
        .font(.system(size: 13))
        .foregroundStyle(SNColor.textPrimary)
        .padding(.horizontal, SNSpacing.m)
        .padding(.vertical, SNSpacing.xs)
        .background(SNColor.card, in: Capsule())
        .overlay(Capsule().stroke(SNColor.borderSubtle))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .task {
            try? await Task.sleep(for: .seconds(8))
            dismiss()
        }
    }
}

/// Shown instead of the app when the store cannot open. Never pretends data is available.
public struct StartupFailureView: View {
    private let message: String
    private let retry: () -> Void

    public init(message: String, retry: @escaping () -> Void) {
        self.message = message
        self.retry = retry
    }

    public var body: some View {
        EmptyState(symbol: "exclamationmark.triangle", title: "Plico couldn't open your notes", message: message) {
            Button("Try Again", action: retry)
                .keyboardShortcut(.defaultAction)
        }
        .frame(minWidth: 480, minHeight: 320)
        .background(SNColor.canvas)
    }
}
