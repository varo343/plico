import AppKit
import SwiftUI

// MARK: - Version history

/// The open note's earlier versions: who changed it and when, each one shown
/// as it was, and put back with one click (⌘Z takes it back again).
struct VersionHistorySheet: View {
    let app: AppModel
    let noteID: UUID
    @State private var versions: [NoteVersionSummary] = []
    @State private var selectedID: UUID?
    @State private var preview: NoteVersion?
    @Environment(\.dismiss) private var dismiss

    private var editor: NoteEditorModel? { app.notes.editor.flatMap { $0.note.id == noteID ? $0 : nil } }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Version History", subtitle: editor?.note.displayTitle ?? "") { dismiss() }
            Divider().overlay(SNColor.borderSubtle)
            if versions.isEmpty {
                EmptyState(symbol: "clock.arrow.circlepath", title: "No earlier versions yet",
                           message: "Plico keeps a version for each stretch of editing, by whoever made it: the newest \(NoteHistoryRecorder.maxVersions) of them.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    list.frame(width: 260)
                    Divider().overlay(SNColor.borderSubtle)
                    VersionPreview(version: preview)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider().overlay(SNColor.borderSubtle)
            footer
        }
        .frame(width: 800, height: 560)
        .background(SNColor.card)
        .foregroundStyle(SNColor.textPrimary)
        .onAppear(perform: load)
        .onChange(of: selectedID) { loadPreview() }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                ForEach(days, id: \.day) { group in
                    Section {
                        ForEach(group.versions) { version in
                            VersionRow(version: version, isLatest: version.id == versions.first?.id,
                                       isSelected: version.id == selectedID) { selectedID = version.id }
                        }
                    } header: {
                        Text(group.title.uppercased())
                            .font(.system(size: 10.5, weight: .semibold)).tracking(0.6)
                            .foregroundStyle(SNColor.textSecondary)
                            .padding(.horizontal, SNSpacing.s).padding(.top, SNSpacing.s).padding(.bottom, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(SNColor.card)
                    }
                }
            }
            .padding(.horizontal, SNSpacing.xs)
            .padding(.bottom, SNSpacing.s)
        }
    }

    private var footer: some View {
        HStack(spacing: SNSpacing.s) {
            Text(isCurrent ? "This is how the note is now." : "Restoring keeps the note's later versions in this list, and ⌘Z takes it back.")
                .font(.system(size: 12)).foregroundStyle(SNColor.textSecondary)
            Spacer()
            Button("Restore This Version") {
                guard let preview, let editor else { return }
                editor.restoreVersion(title: preview.title, blocks: preview.blocks)
                dismiss()
            }
            .buttonStyle(SNCapsuleButtonStyle())
            .disabled(preview == nil || editor == nil || isCurrent)
        }
        .padding(.horizontal, SNSpacing.m)
        .padding(.vertical, SNSpacing.s)
    }

    /// The selected version reads exactly like the note does now.
    private var isCurrent: Bool {
        guard let preview, let editor else { return false }
        return NoteDocument(title: preview.title, blocks: preview.blocks) == NoteDocument(editor.fullNote)
    }

    private var days: [(day: Date, title: String, versions: [NoteVersionSummary])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: versions) { calendar.startOfDay(for: $0.createdAt) }
        return grouped.keys.sorted(by: >).map { day in
            let title = calendar.isDateInToday(day) ? "Today" : calendar.isDateInYesterday(day) ? "Yesterday"
                : day.formatted(.dateTime.weekday(.wide).day().month(.wide))
            return (day, title, grouped[day] ?? [])
        }
    }

    private func load() {
        versions = (try? app.dependencies.history.versions(of: noteID)) ?? []
        selectedID = versions.first?.id
        loadPreview()
    }

    private func loadPreview() {
        preview = selectedID.flatMap { try? app.dependencies.history.version(id: $0) }
    }
}

private struct VersionRow: View {
    let version: NoteVersionSummary
    let isLatest: Bool
    let isSelected: Bool
    let select: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: SNSpacing.xs) {
                CollaboratorAvatar(name: version.author.name, seed: version.author.id ?? version.author.name, size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(version.createdAt.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        if isLatest {
                            Text("Latest").font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(WobblyCapsuleShape(variant: 2).fill(SNColor.accentSun))
                        }
                    }
                    Text(version.author.name).font(.system(size: 11.5)).foregroundStyle(SNColor.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SNSpacing.xs)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: SNRadius.small)
                    .fill(isSelected ? SNColor.accentMint : (isHovered ? SNColor.borderSubtle.opacity(0.45) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .snAnimation(SNMotion.hover, value: isHovered)
        .accessibilityLabel("\(version.createdAt.formatted()), \(version.author.name)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A version as it read: headings, lists, checklists, quotes, pictures and
/// tables, with their bold, italics, links and so on. Not editable.
struct VersionPreview: View {
    let version: NoteVersion?

    var body: some View {
        ScrollView {
            if let version {
                let pages = Dictionary(grouping: Note.ordered(version.blocks), by: \.page)
                VStack(alignment: .leading, spacing: 10) {
                    Text(version.title.isEmpty ? "Untitled" : version.title)
                        .font(SNFont.title)
                        .foregroundStyle(version.title.isEmpty ? SNColor.textSecondary : SNColor.textPrimary)
                        .padding(.bottom, 4)
                    ForEach(pages.keys.sorted(), id: \.self) { page in
                        if pages.count > 1 {
                            Text("Page \(page + 1)").font(.system(size: 11, weight: .semibold)).tracking(0.5)
                                .foregroundStyle(SNColor.textSecondary)
                                .padding(.top, page == 0 ? 0 : SNSpacing.s)
                        }
                        let blocks = pages[page] ?? []
                        ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                            PreviewBlock(block: block, number: Self.number(of: index, in: blocks))
                        }
                    }
                }
                .padding(SNSpacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        }
    }

    /// Numbered rows count up through a run of them at the same indent.
    static func number(of index: Int, in blocks: [NoteBlock]) -> Int {
        let block = blocks[index]
        guard block.type == .numberedItem else { return 0 }
        var number = 1
        var i = index - 1
        while i >= 0, blocks[i].type == .numberedItem || blocks[i].indentLevel > block.indentLevel {
            if blocks[i].type == .numberedItem, blocks[i].indentLevel == block.indentLevel { number += 1 }
            i -= 1
        }
        return number
    }
}

private struct PreviewBlock: View {
    let block: NoteBlock
    let number: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                marker
                content
            }
            if !block.detail.isEmpty {
                Text(PreviewText.attributed(block.detail))
                    .font(.system(size: 13)).foregroundStyle(SNColor.textSecondary)
                    .padding(.leading, 22)
            }
        }
        .padding(.leading, CGFloat(block.indentLevel) * 22)
    }

    @ViewBuilder private var marker: some View {
        switch block.type {
        case .bulletItem: Text("•").font(.system(size: 15, weight: .bold)).foregroundStyle(SNColor.textSecondary)
        case .numberedItem: Text("\(number).").font(.system(size: 14).monospacedDigit()).foregroundStyle(SNColor.textSecondary)
        case .checklistItem:
            Image(systemName: block.isChecked ? "checkmark.square.fill" : "square")
                .font(.system(size: 13)).foregroundStyle(block.isChecked ? SNColor.focusRing : SNColor.textSecondary)
        case .quote: Rectangle().fill(SNColor.borderSubtle).frame(width: 3, height: 18)
        default: EmptyView()
        }
    }

    @ViewBuilder private var content: some View {
        switch block.type {
        case .image:
            VStack(alignment: .leading, spacing: 4) {
                if let image = block.image, let picture = NSImage(data: image.data) {
                    Image(nsImage: picture).resizable().scaledToFit()
                        .frame(maxWidth: min(block.imageWidth ?? 360, 360), maxHeight: 260, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Label("Picture", systemImage: "photo").font(.system(size: 13)).foregroundStyle(SNColor.textSecondary)
                }
                caption
            }
        case .table:
            VStack(alignment: .leading, spacing: 4) {
                if let table = block.table {
                    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                        ForEach(table.rows.indices, id: \.self) { row in
                            GridRow {
                                ForEach(table.rows[row].indices, id: \.self) { column in
                                    Text(PreviewText.attributed(table.rows[row][column]))
                                        .font(.system(size: 13, weight: row == 0 && table.hasHeaderRow ? .semibold : .regular))
                                        .padding(.horizontal, 8).padding(.vertical, 5)
                                        .frame(minWidth: 60, alignment: .leading)
                                        .border(SNColor.borderSubtle, width: 0.5)
                                }
                            }
                        }
                    }
                }
                caption
            }
        default:
            Text(PreviewText.attributed(block.content))
                .font(font)
                .foregroundStyle(block.type == .checklistItem && block.isChecked ? SNColor.textSecondary : SNColor.textPrimary)
                .strikethrough(block.type == .checklistItem && block.isChecked)
                .italic(block.type == .quote)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var caption: some View {
        if !block.content.isEmpty {
            Text(PreviewText.attributed(block.content)).font(.system(size: 12)).foregroundStyle(SNColor.textSecondary)
        }
    }

    private var font: Font {
        switch block.type {
        case .heading1: .system(size: 22, weight: .bold)
        case .heading2: .system(size: 18, weight: .semibold)
        case .heading3: .system(size: 15.5, weight: .semibold)
        default: .system(size: 14.5)
        }
    }
}

enum PreviewText {
    static func attributed(_ text: RichText) -> AttributedString {
        var result = AttributedString()
        for run in text.runs {
            var piece = AttributedString(run.text)
            var intent: InlinePresentationIntent = []
            if run.marks.contains(.bold) { intent.insert(.stronglyEmphasized) }
            if run.marks.contains(.italic) { intent.insert(.emphasized) }
            if run.marks.contains(.code) { intent.insert(.code) }
            if run.marks.contains(.strikethrough) { intent.insert(.strikethrough) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            if run.marks.contains(.underline) { piece.underlineStyle = .single }
            if let link = run.link { piece.link = link }
            result.append(piece)
        }
        return result
    }
}

// MARK: - Note info

/// What's in the note, who made it and changed it, and who it's shared with.
struct NoteInfoSheet: View {
    let app: AppModel
    let noteID: UUID
    @State private var versions: [NoteVersionSummary] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let note = app.notes.editor.flatMap { $0.note.id == noteID ? $0.fullNote : nil }
        VStack(spacing: 0) {
            SheetHeader(title: "Note Info", subtitle: note?.displayTitle ?? "") { dismiss() }
            Divider().overlay(SNColor.borderSubtle)
            if let note {
                ScrollView {
                    VStack(alignment: .leading, spacing: SNSpacing.m) {
                        InfoGroup(title: "History") {
                            InfoRow(label: "Created", value: note.createdAt.formatted(date: .long, time: .shortened))
                            InfoRow(label: "Last edited", value: lastEdited(note))
                            if !editors.isEmpty {
                                HStack(alignment: .center) {
                                    Text("Edited by").font(.system(size: 12.5)).foregroundStyle(SNColor.textSecondary)
                                    Spacer()
                                    HStack(spacing: -6) {
                                        ForEach(editors.prefix(5), id: \.self) { author in
                                            CollaboratorAvatar(name: author.name, seed: author.id ?? author.name, size: 22)
                                                .hoverLabel(author.name)
                                        }
                                    }
                                    Text(editors.map(\.name).joined(separator: ", "))
                                        .font(.system(size: 12.5, weight: .medium)).lineLimit(2).multilineTextAlignment(.trailing)
                                }
                                .padding(.vertical, 5)
                            }
                            InfoRow(label: "Versions kept", value: "\(versions.count) of \(NoteHistoryRecorder.maxVersions)")
                        }
                        InfoGroup(title: "Contents") {
                            let stats = NoteStatistics(note)
                            InfoRow(label: "Words", value: stats.words.formatted())
                            InfoRow(label: "Characters", value: stats.characters.formatted())
                            InfoRow(label: "Rows", value: stats.rows.formatted())
                            if note.pageCount > 1 { InfoRow(label: "Pages", value: note.pageCount.formatted()) }
                            if stats.checklist > 0 { InfoRow(label: "Checklist", value: "\(stats.checked) of \(stats.checklist) done") }
                            if stats.pictures > 0 { InfoRow(label: "Pictures", value: stats.pictures.formatted()) }
                            if stats.tables > 0 { InfoRow(label: "Tables", value: stats.tables.formatted()) }
                        }
                        InfoGroup(title: "Sharing") {
                            InfoRow(label: "Shared", value: sharing)
                        }
                    }
                    .padding(SNSpacing.m)
                }
            }
            Divider().overlay(SNColor.borderSubtle)
            HStack {
                Spacer()
                Button("Version History…") {
                    dismiss()
                    Task { app.showHistory() }
                }
                .buttonStyle(SNCapsuleButtonStyle())
            }
            .padding(.horizontal, SNSpacing.m).padding(.vertical, SNSpacing.s)
        }
        .frame(width: 440, height: 560)
        .background(SNColor.card)
        .foregroundStyle(SNColor.textPrimary)
        .onAppear { versions = (try? app.dependencies.history.versions(of: noteID)) ?? [] }
        .task {
            if app.cloud.isShared(noteID), app.cloud.members[noteID] == nil { await app.cloud.loadMembers(of: noteID) }
        }
    }

    /// Everyone who changed the note, most recent first.
    private var editors: [NoteAuthor] {
        var seen: [NoteAuthor] = []
        for version in versions where !seen.contains(where: { $0.isSamePerson(as: version.author) }) { seen.append(version.author) }
        return seen
    }

    private func lastEdited(_ note: Note) -> String {
        let date = note.updatedAt.formatted(date: .long, time: .shortened)
        guard let author = versions.first?.author else { return date }
        return "\(date) · \(author.name)"
    }

    private var sharing: String {
        let cloud = app.cloud
        guard cloud.isShared(noteID) else { return "No: only on this Mac" }
        let others = (cloud.members[noteID] ?? []).filter { $0.userID != cloud.account?.id && $0.kind != .owner }
        if cloud.isOwner(of: noteID) {
            return others.isEmpty ? "Yes, by you" : "By you, with \(others.map(\.name).joined(separator: ", "))"
        }
        let owner = cloud.members[noteID]?.first { $0.kind == .owner }?.name
        return owner.map { "With you, by \($0)" } ?? "With you"
    }
}

/// Words, characters and the rest, counted over every page.
struct NoteStatistics: Equatable {
    var words = 0
    var characters = 0
    var rows = 0
    var checklist = 0
    var checked = 0
    var pictures = 0
    var tables = 0

    init(_ note: Note) {
        var texts = [note.title]
        for block in note.blocks {
            texts.append(block.content.plainText)
            texts.append(block.detail.plainText)
            if block.type == .table { tables += 1 }
            if block.type == .checklistItem {
                checklist += 1
                if block.isChecked { checked += 1 }
            }
            if !block.type.isMedia, !block.content.plainText.trimmingCharacters(in: .whitespaces).isEmpty { rows += 1 }
            if block.image != nil { pictures += 1 }
            if let table = block.table {
                texts += table.rows.flatMap { $0.map(\.plainText) }
                pictures += table.images.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } }
            }
        }
        for text in texts {
            characters += text.count
            words += text.split { $0.isWhitespace || $0.isNewline }.count
        }
    }
}

private struct SheetHeader: View {
    let title: String
    let subtitle: String
    let close: () -> Void

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 16, weight: .semibold))
                if !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(SNColor.textSecondary).lineLimit(1)
                }
            }
            Spacer()
            Button("Done", action: close)
                .buttonStyle(SNCapsuleButtonStyle())
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, SNSpacing.m)
        .padding(.vertical, SNSpacing.s)
    }
}

private struct InfoGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.system(size: 10.5, weight: .semibold)).tracking(0.6)
                .foregroundStyle(SNColor.textSecondary).padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, SNSpacing.s).padding(.vertical, 6)
                .background(SNColor.canvas, in: RoundedRectangle(cornerRadius: SNRadius.standard))
                .overlay(RoundedRectangle(cornerRadius: SNRadius.standard).strokeBorder(SNColor.borderSubtle, lineWidth: 1))
        }
    }
}

private struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(SNColor.textSecondary)
            Spacer(minLength: SNSpacing.m)
            Text(value).font(.system(size: 12.5, weight: .medium)).multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 5)
    }
}
