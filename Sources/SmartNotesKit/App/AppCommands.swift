import AppKit
import SwiftUI

/// Menu bar commands. `app` is nil while the store failed to open.
public struct AppCommands: Commands {
    private let app: AppModel?

    public init(app: AppModel?) {
        self.app = app
    }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Note") { app?.createNote() }
                .keyboardShortcut("n")
                .disabled(app == nil)
            // Also: drop .md files on the note list, or Open With ▸ Plico in Finder.
            Button("Open Markdown…") { app?.chooseMarkdownFiles() }
                .keyboardShortcut("o")
                .disabled(app == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { app?.notes.flush() }
                .keyboardShortcut("s")
                .disabled(app == nil)
            Button("Export All Notes…") { app?.exportAllNotes() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(app == nil)
        }
        CommandMenu("Note") {
            Group {
                Button("Search Notes") {
                    app?.destination = .notes
                    app?.notes.requestSearchFocus()
                }
                .keyboardShortcut("f")
                Divider()
                Button("Pin / Unpin") { withSelection { app?.notes.togglePin($0) } }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Duplicate") { withSelection { app?.notes.duplicate($0) } }
                    .keyboardShortcut("d")
                Button("Move to Trash") { moveToTrashUnlessEditingText() }
                    .keyboardShortcut(.delete)
            }
            .disabled(app == nil)
            Divider()
            // A note kept as a book: its pages, one at a time.
            Group {
                Button("New Page") { app?.notes.editor?.addPage() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Next Page") { app?.notes.editor.map { $0.goToPage($0.currentPage + 1) } }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                    .disabled(app?.notes.editor.map { $0.currentPage >= $0.pageCount - 1 } ?? true)
                Button("Previous Page") { app?.notes.editor.map { $0.goToPage($0.currentPage - 1) } }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                    .disabled((app?.notes.editor?.currentPage ?? 0) == 0)
                Button("Delete Page") { app?.notes.editor?.deletePage() }
                    .disabled((app?.notes.editor?.pageCount ?? 1) < 2)
            }
            .disabled(app?.notes.editor == nil || app?.destination.showsEditor == false)
            Divider()
            Group {
                Button("Version History…") { app?.showHistory() }
                    .keyboardShortcut("y", modifiers: [.command, .option])
                Button("Note Info") { app?.showInfo() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
            .disabled(app?.notes.editor == nil || app?.destination.showsEditor == false)
        }
        CommandMenu("Format") {
            // Inline marks go to the focused block's text view (no-op elsewhere).
            Button("Bold") { EditorActions.toggle(.bold) }.keyboardShortcut("b")
            Button("Italic") { EditorActions.toggle(.italic) }.keyboardShortcut("i")
            Button("Underline") { EditorActions.toggle(.underline) }.keyboardShortcut("u")
            Button("Strikethrough") { EditorActions.toggle(.strikethrough) }.keyboardShortcut("x", modifiers: [.command, .shift])
            Button("Inline Code") { EditorActions.toggle(.code) }
            Button("Link…") { EditorActions.editLink() }.keyboardShortcut("k")
            Divider()
            Button("Body") { blockType(.paragraph) }.keyboardShortcut("0", modifiers: [.command, .option])
            Button("Heading 1") { blockType(.heading1) }.keyboardShortcut("1", modifiers: [.command, .option])
            Button("Heading 2") { blockType(.heading2) }.keyboardShortcut("2", modifiers: [.command, .option])
            Button("Heading 3") { blockType(.heading3) }.keyboardShortcut("3", modifiers: [.command, .option])
            Button("Bulleted List") { blockType(.bulletItem) }.keyboardShortcut("7", modifiers: [.command, .shift])
            Button("Numbered List") { blockType(.numberedItem) }.keyboardShortcut("8", modifiers: [.command, .shift])
            Button("Checklist") { blockType(.checklistItem) }.keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Quote") { blockType(.quote) }
            Divider()
            Button("Indent") { indent(1) }.keyboardShortcut("]")
            Button("Outdent") { indent(-1) }.keyboardShortcut("[")
            // ⌃⌘↑/↓ as in Apple Notes; plain arrow shortcuts stay with text navigation.
            Button("Move Block Up") { app?.notes.editor?.moveBlock(by: -1) }.keyboardShortcut(.upArrow, modifiers: [.command, .control])
            Button("Move Block Down") { app?.notes.editor?.moveBlock(by: 1) }.keyboardShortcut(.downArrow, modifiers: [.command, .control])
            // Also ⌥-drag a row's grip, or right click ▸ Duplicate.
            Button("Duplicate Row") { app?.notes.editor?.duplicateBlock() }.keyboardShortcut("d", modifiers: [.command, .shift])
            Divider()
            // Opens the block's nested text, or closes it when the caret is inside.
            Button("Nested Text") { app?.notes.editor?.toggleNestedText() }.keyboardShortcut("n", modifiers: [.command, .option])
            Button("Insert Image…") { app?.notes.editor?.chooseImages() }.keyboardShortcut("i", modifiers: [.command, .option])
            // Also "/table", or paste a Markdown table. Right click a cell for every table tool.
            Menu("Table") {
                Button("Insert Table") { app?.notes.editor?.insertTable() }
                    .keyboardShortcut("t", modifiers: [.command, .option])
                    .disabled(app?.notes.editor == nil)
                Divider()
                Group {
                    Button("Insert Row Above") { app?.notes.editor?.insertTableRow(below: false) }
                    Button("Insert Row Below") { app?.notes.editor?.insertTableRow(below: true) }
                    Button("Insert Column Left") { app?.notes.editor?.insertTableColumn(right: false) }
                    Button("Insert Column Right") { app?.notes.editor?.insertTableColumn(right: true) }
                    Divider()
                    Button("Delete Row") { app?.notes.editor?.deleteTableRow() }
                    Button("Delete Column") { app?.notes.editor?.deleteTableColumn() }
                    Divider()
                    Button("Header Row") { app?.notes.editor?.toggleTableHeaderRow() }
                    Button("Sort Rows Ascending") { app?.notes.editor?.sortTable(ascending: true) }
                    Button("Sort Rows Descending") { app?.notes.editor?.sortTable(ascending: false) }
                    Divider()
                    Button("Delete Table") { app?.notes.editor?.deleteTable() }
                }
                .disabled(app?.notes.editor?.activeTableCell == nil)
            }
            Divider()
            // Two columns side by side; the first move right starts the right one.
            Button("Move to Right Column") { app?.notes.editor?.moveSelection(toColumn: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .control])
            Button("Move to Left Column") { app?.notes.editor?.moveSelection(toColumn: 0) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .control])
            Divider()
            // Lists only; with several rows selected, just those rows.
            Menu("Sort Rows") {
                Section("Severity") {
                    Button(RowSortOrder.severity.title(reversed: false)) { app?.notes.editor?.sortRows(by: .severity) }
                        .keyboardShortcut("s", modifiers: [.command, .option])
                    Button(RowSortOrder.severity.title(reversed: true)) { app?.notes.editor?.sortRows(by: .severity, reversed: true) }
                        .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                }
                Section("Completion") {
                    Button(RowSortOrder.completion.title(reversed: false)) { app?.notes.editor?.sortRows(by: .completion) }
                    Button(RowSortOrder.completion.title(reversed: true)) { app?.notes.editor?.sortRows(by: .completion, reversed: true) }
                }
            }
            Toggle("Move Checked Rows Down", isOn: Binding(
                get: { app?.notes.movesCheckedRowsDown ?? true },
                set: { app?.notes.movesCheckedRowsDown = $0 }
            ))
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { app?.openSettings() }
                .keyboardShortcut(",")
                .disabled(app == nil)
        }
        CommandGroup(after: .sidebar) {
            Button(app?.isListVisible == false ? "Show Note List" : "Hide Note List") { app?.isListVisible.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Divider()
            ForEach(Array(SidebarDestination.primary.enumerated()), id: \.element) { index, destination in
                Button(destination.title) { app?.destination = destination }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Divider()
        }
    }

    private func blockType(_ type: BlockType) {
        app?.notes.editor?.setBlockType(type)
    }

    private func indent(_ delta: Int) {
        guard let editor = app?.notes.editor, let id = editor.activeBlockID else { return }
        editor.indentBlock(id, by: delta)
    }

    private func withSelection(_ body: (UUID) -> Void) {
        guard let app, app.destination == .notes, let id = app.notes.selectedNoteID else { return }
        body(id)
    }

    /// ⌘⌫ is also "delete to line start" in text. Menu shortcuts fire before
    /// the text view sees the key, so hand it back when the user is typing.
    private func moveToTrashUnlessEditingText() {
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
            textView.doCommand(by: #selector(NSResponder.deleteToBeginningOfLine(_:)))
            return
        }
        withSelection { app?.notes.moveToTrash($0) }
    }
}
