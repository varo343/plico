import AppKit
import SwiftUI

/// A table block in the editor: the grid of editable cells and "+" buttons on
/// hover to add a row or a column. Its tools are in the note's top bar while a
/// cell has the caret (`TableToolbar`).
///
/// Keyboard: Tab / ⇧Tab move between cells (Tab in the last cell adds a row),
/// Return goes to the cell below, ⇧Return breaks the line inside a cell,
/// arrows leave a cell at its edges. Right click a cell for every table tool.
struct TableBlockView: View {
    let blockID: UUID
    let table: NoteTable
    let defaults: EditorDefaults
    let model: NoteEditorModel
    @State private var isHovered = false

    private var activeCell: TableCellPosition? {
        model.activeTableCell?.blockID == blockID ? model.activeTableCell : nil
    }

    @Environment(\.tableOverflow) private var overflow

    var body: some View {
        TableOverflowLayout(extra: overflow) { grid }
    }

    private var grid: some View {
        TableGridLayout(columns: table.columnCount) {
            ForEach(0..<table.rowCount, id: \.self) { row in
                ForEach(0..<table.columnCount, id: \.self) { column in
                    cell(row: row, column: column)
                }
            }
        }
            .background(SNColor.borderSubtle)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(SNColor.borderSubtle, lineWidth: 1))
            // "+" buttons just outside the grid, so nothing moves when they appear.
            .overlay(alignment: .trailing) {
                if isHovered || activeCell != nil {
                    TableAddButton(help: "Add a column") { model.insertTableColumn(right: true, at: lastCell(row: activeCell?.row ?? 0)) }
                        .offset(x: 22)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                if isHovered || activeCell != nil {
                    TableAddButton(help: "Add a row") {
                        model.insertTableRow(below: true, at: TableCellPosition(blockID: blockID, row: table.rowCount - 1, column: activeCell?.column ?? 0))
                    }
                    .offset(y: 11)
                    .transition(.opacity)
                }
            }
            .padding(.trailing, 30) // room for the column "+"
            .padding(.bottom, 14)   // and the row "+"
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .snAnimation(SNMotion.hover, value: isHovered)
            .snAnimation(SNMotion.hover, value: activeCell)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Table, \(table.rowCount) rows, \(table.columnCount) columns")
    }

    private func lastCell(row: Int) -> TableCellPosition {
        TableCellPosition(blockID: blockID, row: row, column: table.columnCount - 1)
    }

    private func cell(row: Int, column: Int) -> some View {
        let position = TableCellPosition(blockID: blockID, row: row, column: column)
        let isHeader = table.isHeader(row: row)
        var style = BlockTextStyle(type: .paragraph, defaults: defaults, isChecked: false)
        style.baseSize = max(defaults.fontSize.points - 1, 11)
        style.lineHeight = (style.baseSize * 1.45).rounded()
        if isHeader { style.weight = .semibold }
        let alignment = table.alignments[column]
        // The text view fills the cell (its margins included), so a click
        // anywhere in the cell puts the caret there.
        return VStack(alignment: alignment.horizontal, spacing: 0) {
            let images = table.images(row: row, column: column)
            if !images.isEmpty {
                TableCellImages(images: images, alignment: alignment) { id in
                    model.removeTableCellImage(id, at: position)
                } addMore: {
                    model.chooseTableCellImages(at: position)
                } focus: {
                    model.focusTableCell(position, offset: .max)
                }
                .padding(.horizontal, TableCellView.inset.width)
                .padding(.top, TableCellView.inset.height + 2)
            }
            TableCellView(
                content: table[row, column],
                style: style,
                alignment: alignment.textAlignment,
                cell: position,
                focusRequest: model.tableFocusRequest?.cell == position ? model.tableFocusRequest : nil,
                model: model
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isHeader ? SNColor.canvas : SNColor.card)
        .overlay {
            if activeCell == position {
                Rectangle().strokeBorder(SNColor.focusRing.opacity(0.8), lineWidth: 1.5)
            }
        }
    }
}

/// How far a table may grow past the text column, into the margin on its
/// right (set by the editor; 0 inside a two-column note).
private struct TableOverflowKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var tableOverflow: CGFloat {
        get { self[TableOverflowKey.self] }
        set { self[TableOverflowKey.self] = newValue }
    }
}

/// Offers its content the row's width plus `extra`, and reports no more than
/// the row's width: a wide table spills into the margin without moving
/// anything else.
struct TableOverflowLayout: Layout {
    var extra: CGFloat

    private func childSize(_ proposal: ProposedViewSize, _ subviews: Subviews) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width.map { $0 + extra }, height: nil)) ?? .zero
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = childSize(proposal, subviews)
        return CGSize(width: min(size.width, proposal.width ?? size.width), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let size = childSize(ProposedViewSize(width: bounds.width, height: nil), subviews)
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(size))
    }
}

/// A cell's pictures, side by side and wrapping onto more lines when the
/// column is narrow. One picture is at most 240 points wide, several at most
/// 160 each; never wider than the column, always in proportion. Right click
/// a picture to remove it or add more.
private struct TableCellImages: View {
    let images: [NoteImage]
    let alignment: NoteTable.Alignment
    let remove: (UUID) -> Void
    let addMore: () -> Void
    let focus: () -> Void

    var body: some View {
        let pictures = images.compactMap { image in NoteImageCache.picture(for: image).map { (image.id, $0) } }
        let limit: CGFloat = pictures.count > 1 ? 160 : 240
        CellImagesLayout(
            sizes: pictures.map { _, picture in
                let width = min(max(picture.size.width, 24), limit)
                return CGSize(width: width, height: picture.size.width > 0 ? width * picture.size.height / picture.size.width : width)
            },
            alignment: alignment
        ) {
            ForEach(pictures, id: \.0) { id, picture in
                Image(nsImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                    .onTapGesture(perform: focus)
                    .contextMenu {
                        Button("Add Images…", action: addMore)
                        Button("Remove Image") { remove(id) }
                    }
                    .accessibilityLabel("Picture")
            }
        }
    }
}

/// Lays pictures out in lines: each at its own size, scaled down to fit the
/// width offered, wrapping when the line is full.
private struct CellImagesLayout: Layout {
    /// The largest each picture may be.
    let sizes: [CGSize]
    let alignment: NoteTable.Alignment
    var spacing: CGFloat = 6

    /// Every picture's frame, and the size they take, for a given width (nil: one line).
    private func frames(width: CGFloat?) -> ([CGRect], CGSize) {
        var frames: [CGRect] = []
        var lines: [(range: Range<Int>, width: CGFloat)] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, lineStart = 0, widest: CGFloat = 0
        for (index, natural) in sizes.enumerated() {
            let scale = width.map { min(1, $0 / max(natural.width, 1)) } ?? 1
            let size = CGSize(width: (natural.width * scale).rounded(), height: (natural.height * scale).rounded())
            if let width, x > 0, x + size.width > width {
                lines.append((lineStart..<index, x - spacing))
                widest = max(widest, x - spacing)
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
                lineStart = index
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        if !sizes.isEmpty {
            lines.append((lineStart..<sizes.count, x - spacing))
            widest = max(widest, x - spacing)
        }
        let total = CGSize(width: width ?? widest, height: sizes.isEmpty ? 0 : y + lineHeight)
        // Each line follows the column's alignment.
        for line in lines {
            let shift: CGFloat = switch alignment {
            case .leading: 0
            case .center: ((total.width - line.width) / 2).rounded()
            case .trailing: total.width - line.width
            }
            for index in line.range { frames[index].origin.x += max(shift, 0) }
        }
        return (frames, total)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let width = proposal.width, width.isFinite else { return frames(width: nil).1 }
        return frames(width: width).1
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (frames, _) = frames(width: bounds.width)
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

extension NoteTable.Alignment {
    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var textAlignment: NSTextAlignment {
        switch self {
        case .leading: .left
        case .center: .center
        case .trailing: .right
        }
    }

    var symbol: String {
        switch self {
        case .leading: "text.alignleft"
        case .center: "text.aligncenter"
        case .trailing: "text.alignright"
        }
    }

    var title: String {
        switch self {
        case .leading: "Align Left"
        case .center: "Align Center"
        case .trailing: "Align Right"
        }
    }
}

private struct TableAddButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MotionIcon(symbol: "plus", size: 10, weight: .bold)
                .foregroundStyle(SNColor.textSecondary)
        }
        .buttonStyle(SNIconButtonStyle(shape: .rounded(9), size: CGSize(width: 20, height: 20)))
        .background(SNColor.card, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(SNColor.borderSubtle, lineWidth: 1))
        .hoverLabel(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Tools

/// In the note's top bar while a table cell has the caret (in place of the
/// formatting bar): rows, columns, alignment, header row, sorting and the rest.
struct TableToolbar: View {
    let table: NoteTable
    let cell: TableCellPosition
    let model: NoteEditorModel

    private static let buttonSize = CGSize(width: 34, height: 30)
    private static let textPadding: CGFloat = 10

    var body: some View {
        HStack(spacing: 2) {
            // Capsule highlights, as in the formatting bar: the first one's
            // left end follows the bar's round end.
            SNDropdown(minWidth: 210, shape: .capsule, labelPadding: Self.textPadding, size: Self.buttonSize,
                       entries: { TableMenu.rowEntries(table: table, cell: cell, model: model) }) {
                Label { Text("Row") } icon: { MotionIcon(symbol: "rectangle.split.1x2", size: nil) }.labelStyle(.titleAndIcon).font(.system(size: 12.5, weight: .medium))
            }
            .hoverLabel("Insert, move or delete rows")
            SNDropdown(minWidth: 210, shape: .capsule, labelPadding: Self.textPadding, size: Self.buttonSize,
                       entries: { TableMenu.columnEntries(table: table, cell: cell, model: model) }) {
                Label { Text("Column") } icon: { MotionIcon(symbol: "rectangle.split.2x1", size: nil) }.labelStyle(.titleAndIcon).font(.system(size: 12.5, weight: .medium))
            }
            .hoverLabel("Insert, move or delete columns")
            divider
            ForEach(NoteTable.Alignment.allCases, id: \.self) { alignment in
                Button { model.setTableAlignment(alignment, at: cell) } label: {
                    MotionIcon(symbol: alignment.symbol, size: 12, weight: .semibold)
                }
                .buttonStyle(SNIconButtonStyle(isActive: table.alignments[cell.column] == alignment, shape: .capsule, size: Self.buttonSize))
                .hoverLabel(alignment.title + " (this column)")
                .accessibilityLabel(alignment.title)
            }
            divider
            Button { model.toggleTableHeaderRow(at: cell) } label: {
                MotionIcon(symbol: "rectangle.topthird.inset.filled", size: 12, weight: .semibold)
            }
            .buttonStyle(SNIconButtonStyle(isActive: table.hasHeaderRow, shape: .capsule, size: Self.buttonSize))
            .hoverLabel(table.hasHeaderRow ? "Header row: on" : "Header row: off")
            .accessibilityLabel("Header Row")
            Button { model.chooseTableCellImages(at: cell) } label: {
                MotionIcon(symbol: "photo", size: 12, weight: .semibold)
            }
            .buttonStyle(SNIconButtonStyle(shape: .capsule, size: Self.buttonSize))
            .hoverLabel("Add images to this cell")
            .accessibilityLabel("Add Images to Cell")
            SNDropdown(minWidth: 220, shape: .capsule, showsChevron: false, size: Self.buttonSize, entries: { TableMenu.sortEntries(cell: cell, model: model) }) {
                MotionIcon(symbol: "arrow.up.arrow.down", size: 12, weight: .semibold)
            }
            .hoverLabel("Sort rows by this column")
            SNDropdown(minWidth: 220, shape: .capsule, showsChevron: false, size: Self.buttonSize, entries: { TableMenu.tableEntries(cell: cell, model: model) }) {
                MotionIcon(symbol: "ellipsis", size: 12, weight: .semibold)
            }
            .hoverLabel("More")
        }
        .foregroundStyle(SNColor.textPrimary)
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .background(SNColor.card, in: Capsule())
        .overlay(Capsule().strokeBorder(SNColor.borderSubtle, lineWidth: 1))
        .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table")
    }

    private var divider: some View {
        Rectangle().fill(SNColor.borderSubtle).frame(width: 1, height: 16).padding(.horizontal, 3)
    }
}

/// The table tools as menu entries: the toolbar's dropdowns and the cell's right-click menu.
@MainActor
enum TableMenu {
    private static func item(_ title: String, _ icon: String, shortcut: String? = nil, checked: Bool = false, destructive: Bool = false,
                             _ action: @escaping () -> Void) -> SNMenuEntry {
        .item(SNMenuItem(title: title, icon: icon, isChecked: checked, isDestructive: destructive, shortcut: shortcut, action: action))
    }

    static func rowEntries(table: NoteTable, cell: TableCellPosition, model: NoteEditorModel) -> [SNMenuEntry] {
        var entries: [SNMenuEntry] = [
            item("Insert Row Above", "arrow.up.to.line") { model.insertTableRow(below: false, at: cell) },
            item("Insert Row Below", "arrow.down.to.line") { model.insertTableRow(below: true, at: cell) },
        ]
        if !table.isHeader(row: cell.row) {
            if cell.row > table.firstBodyRow { entries.append(item("Move Row Up", "arrow.up") { model.moveTableRow(by: -1, at: cell) }) }
            if cell.row + 1 < table.rowCount { entries.append(item("Move Row Down", "arrow.down") { model.moveTableRow(by: 1, at: cell) }) }
        }
        entries.append(.divider())
        entries.append(item(table.rowCount > 1 ? "Delete Row" : "Delete Table", "trash", destructive: true) { model.deleteTableRow(at: cell) })
        return entries
    }

    static func columnEntries(table: NoteTable, cell: TableCellPosition, model: NoteEditorModel) -> [SNMenuEntry] {
        var entries: [SNMenuEntry] = [
            item("Insert Column Left", "arrow.left.to.line") { model.insertTableColumn(right: false, at: cell) },
            item("Insert Column Right", "arrow.right.to.line") { model.insertTableColumn(right: true, at: cell) },
        ]
        if cell.column > 0 { entries.append(item("Move Column Left", "arrow.left") { model.moveTableColumn(by: -1, at: cell) }) }
        if cell.column + 1 < table.columnCount { entries.append(item("Move Column Right", "arrow.right") { model.moveTableColumn(by: 1, at: cell) }) }
        entries.append(.divider())
        for alignment in NoteTable.Alignment.allCases {
            entries.append(item(alignment.title, alignment.symbol, checked: table.alignments[cell.column] == alignment) {
                model.setTableAlignment(alignment, at: cell)
            })
        }
        entries.append(.divider())
        entries.append(item(table.columnCount > 1 ? "Delete Column" : "Delete Table", "trash", destructive: true) { model.deleteTableColumn(at: cell) })
        return entries
    }

    static func sortEntries(cell: TableCellPosition, model: NoteEditorModel) -> [SNMenuEntry] {
        [
            .header("Sort rows by this column"),
            item("Ascending (A → Z, 1 → 9)", "arrow.up") { model.sortTable(ascending: true, at: cell) },
            item("Descending (Z → A, 9 → 1)", "arrow.down") { model.sortTable(ascending: false, at: cell) },
        ]
    }

    static func tableEntries(cell: TableCellPosition, model: NoteEditorModel) -> [SNMenuEntry] {
        [
            item("Copy Table", "doc.on.doc") { copy(of: cell.blockID, model: model) },
            item("Copy as Markdown", "doc.plaintext") { copyMarkdown(of: cell.blockID, model: model) },
            .divider(),
            item("Delete Table", "trash", destructive: true) { model.deleteTable(cell.blockID) },
        ]
    }

    /// Right click on a cell: its text tools, then every table tool.
    static func cellEntries(cell: TableCellPosition, model: NoteEditorModel, textView: NSTextView) -> [SNMenuEntry] {
        guard let table = model.table(of: cell.blockID) else { return [] }
        var entries: [SNMenuEntry] = []
        if textView.selectedRange().length > 0 {
            entries.append(item("Cut", "scissors", shortcut: "⌘X") { textView.cut(nil) })
            entries.append(item("Copy", "doc.on.clipboard", shortcut: "⌘C") { textView.copy(nil) })
        }
        entries.append(item("Paste", "clipboard", shortcut: "⌘V") { textView.paste(nil) })
        entries.append(.divider())
        let imageCount = table.images(row: cell.row, column: cell.column).count
        entries.append(item("Add Images…", "photo") { model.chooseTableCellImages(at: cell) })
        if imageCount > 0 {
            entries.append(item(imageCount == 1 ? "Remove Image" : "Remove \(imageCount) Images", "xmark.circle") {
                model.removeTableCellImages(at: cell)
            })
        }
        entries.append(.divider())
        entries += rowEntries(table: table, cell: cell, model: model).filter(isNotDelete)
        entries.append(.divider())
        entries += columnEntries(table: table, cell: cell, model: model).filter(isNotDelete).filter { entry in
            if case .item(let item) = entry { return !item.title.hasPrefix("Align") }
            return true
        }
        entries.append(.divider())
        entries.append(item("Header Row", "rectangle.topthird.inset.filled", checked: table.hasHeaderRow) { model.toggleTableHeaderRow(at: cell) })
        entries.append(item("Sort Ascending by Column", "arrow.up") { model.sortTable(ascending: true, at: cell) })
        entries.append(item("Sort Descending by Column", "arrow.down") { model.sortTable(ascending: false, at: cell) })
        entries.append(item("Copy Table", "doc.on.doc") { copy(of: cell.blockID, model: model) })
        entries.append(item("Copy Table as Markdown", "doc.plaintext") { copyMarkdown(of: cell.blockID, model: model) })
        entries.append(.divider())
        if table.rowCount > 1 { entries.append(item("Delete Row", "minus.square", destructive: true) { model.deleteTableRow(at: cell) }) }
        if table.columnCount > 1 { entries.append(item("Delete Column", "minus.square", destructive: true) { model.deleteTableColumn(at: cell) }) }
        entries.append(item("Delete Table", "trash", destructive: true) { model.deleteTable(cell.blockID) })
        return entries.reduce(into: []) { result, entry in
            // No divider first, last or twice in a row.
            if case .divider = entry {
                if result.isEmpty { return }
                if case .divider = result[result.count - 1] { return }
            }
            result.append(entry)
        }
    }

    private static func isNotDelete(_ entry: SNMenuEntry) -> Bool {
        switch entry {
        case .item(let item): !item.isDestructive
        case .divider: false
        case .header: true
        }
    }

    /// The whole table: a real table with its pictures in Teams, Outlook or
    /// Mail, Markdown in plain-text apps, lossless in Plico.
    static func copy(of blockID: UUID, model: NoteEditorModel) {
        BlockClipboard.write(model.paragraphs(ofBlocks: [blockID]))
    }

    /// The table as Markdown source for other apps, and lossless for Plico.
    static func copyMarkdown(of blockID: UUID, model: NoteEditorModel) {
        BlockClipboard.write(model.paragraphs(ofBlocks: [blockID]), rich: false)
    }
}

// MARK: - Layout

/// Lays the cells out row by row: each column as wide as its widest cell's
/// text (within limits), narrowed to fit the space offered; each row as tall
/// as its tallest cell. `spacing` shows the grid's background as lines.
struct TableGridLayout: Layout {
    let columns: Int
    var spacing: CGFloat = 1
    var minColumnWidth: CGFloat = 72
    var maxNaturalWidth: CGFloat = 320

    struct Cache {
        var natural: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(natural: naturalWidths(subviews))
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.natural = naturalWidths(subviews)
    }

    private func naturalWidths(_ subviews: Subviews) -> [CGFloat] {
        var widths = Array(repeating: minColumnWidth, count: max(columns, 1))
        for (index, subview) in subviews.enumerated() {
            let column = index % max(columns, 1)
            let width = min(subview.sizeThatFits(.unspecified).width, maxNaturalWidth)
            widths[column] = max(widths[column], width.isFinite ? ceil(width) : minColumnWidth)
        }
        return widths
    }

    /// Wide columns give up room first: narrow ones keep their width while
    /// they fit an equal share of what's left.
    func columnWidths(natural: [CGFloat], available: CGFloat?) -> [CGFloat] {
        guard let available, available.isFinite else { return natural }
        let room = available - spacing * CGFloat(natural.count + 1)
        guard natural.reduce(0, +) > room else { return natural }
        var result = natural
        var remaining = room
        var open = natural.indices.sorted { natural[$0] < natural[$1] }
        while let index = open.first {
            let share = remaining / CGFloat(open.count)
            if natural[index] <= share {
                remaining -= natural[index]
                open.removeFirst()
            } else {
                for other in open { result[other] = max(floor(share), minColumnWidth) }
                break
            }
        }
        return result
    }

    private func rowHeights(_ subviews: Subviews, widths: [CGFloat]) -> [CGFloat] {
        let count = max(columns, 1)
        var heights = Array(repeating: CGFloat(0), count: (subviews.count + count - 1) / count)
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: widths[index % count], height: nil))
            heights[index / count] = max(heights[index / count], ceil(size.height))
        }
        return heights
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let widths = columnWidths(natural: cache.natural, available: proposal.width)
        let heights = rowHeights(subviews, widths: widths)
        return CGSize(width: widths.reduce(0, +) + spacing * CGFloat(widths.count + 1),
                      height: heights.reduce(0, +) + spacing * CGFloat(heights.count + 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let widths = columnWidths(natural: cache.natural, available: bounds.width)
        let heights = rowHeights(subviews, widths: widths)
        let count = max(columns, 1)
        var y = bounds.minY + spacing
        for row in heights.indices {
            var x = bounds.minX + spacing
            for column in 0..<count {
                let index = row * count + column
                guard index < subviews.count else { break }
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: widths[column], height: heights[row]))
                x += widths[column] + spacing
            }
            y += heights[row] + spacing
        }
    }
}

// MARK: - Cell text

/// One editable cell: rich text like a block (⌘B, ⌘I, links from paste),
/// measured like a block, with table keys (see `TableBlockView`).
struct TableCellView: NSViewRepresentable {
    let content: RichText
    let style: BlockTextStyle
    let alignment: NSTextAlignment
    let cell: TableCellPosition
    let focusRequest: TableFocusRequest?
    let model: NoteEditorModel

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TableCellNSTextView {
        let view = TableCellNSTextView()
        view.delegate = context.coordinator
        view.coordinator = context.coordinator
        context.coordinator.parent = self
        apply(to: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ view: TableCellNSTextView, context: Context) {
        context.coordinator.parent = self
        if content != context.coordinator.lastContent || style != context.coordinator.lastStyle
            || alignment != context.coordinator.lastAlignment {
            apply(to: view, coordinator: context.coordinator)
        }
        view.setAccessibilityLabel("Row \(cell.row + 1), column \(cell.column + 1)")
        if let request = focusRequest, request.token != context.coordinator.handledFocusToken {
            context.coordinator.handledFocusToken = request.token
            view.focus(atUTF16Offset: request.offset, length: request.length)
        }
    }

    /// The cell's margins, inside the text view so clicks there reach it.
    static let inset = NSSize(width: 9, height: 6)

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TableCellNSTextView, context: Context) -> CGSize? {
        let inset = Self.inset
        // Asked how wide it would like to be: its text on one line per paragraph.
        guard let width = proposal.width, width.isFinite else {
            return CGSize(width: nsView.naturalWidth() + inset.width * 2, height: style.lineHeight + inset.height * 2)
        }
        let height = nsView.height(forWidth: max(width - inset.width * 2, 1), minimumLineHeight: style.lineHeight) + inset.height * 2
        // Placed in a taller row: fills it, so the empty part takes clicks too.
        if let proposed = proposal.height, proposed.isFinite { return CGSize(width: width, height: max(height, proposed)) }
        return CGSize(width: width, height: height)
    }

    private func apply(to view: TableCellNSTextView, coordinator: Coordinator) {
        let selection = view.selectedRange()
        coordinator.isApplying = true
        let text = NSMutableAttributedString(attributedString: RichTextAttributes.attributedString(for: content, style: style))
        text.alignAll(alignment)
        view.textStorage?.setAttributedString(text)
        var typing = RichTextAttributes.typingAttributes(style: style)
        typing.align(alignment)
        view.typingAttributes = typing
        let length = content.utf16Length
        if selection.location <= length {
            view.setSelectedRange(NSRange(location: selection.location, length: min(selection.length, length - selection.location)))
        }
        coordinator.isApplying = false
        coordinator.lastContent = content
        coordinator.lastStyle = style
        coordinator.lastAlignment = alignment
        view.invalidateIntrinsicContentSize()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TableCellView?
        var lastContent: RichText?
        var lastStyle: BlockTextStyle?
        var lastAlignment: NSTextAlignment?
        var isApplying = false
        var handledFocusToken: UUID?

        func textDidChange(_ notification: Notification) {
            guard !isApplying, let parent, let view = notification.object as? NSTextView, let storage = view.textStorage else { return }
            let content = RichTextAttributes.richText(from: storage)
            lastContent = content
            parent.model.setTableCell(content, at: parent.cell)
            view.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplying, let parent, let view = notification.object as? NSTextView,
                  view.window?.firstResponder === view else { return }
            let range = view.selectedRange()
            parent.model.updateTableCellSelection(parent.cell, range: range.location..<(range.location + range.length))
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let parent, let view = textView as? TableCellNSTextView else { return false }
            let selection = view.selectedRange()
            let length = view.string.utf16.count
            switch selector {
            case #selector(NSResponder.insertTab(_:)):
                parent.model.moveFromTableCell(parent.cell, .next)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                parent.model.moveFromTableCell(parent.cell, .previous)
                return true
            case #selector(NSResponder.insertNewline(_:)):
                parent.model.moveFromTableCell(parent.cell, .down)
                return true
            case #selector(NSResponder.moveUp(_:)) where view.isCaretOnFirstLine:
                return parent.model.moveFromTableCell(parent.cell, .up)
            case #selector(NSResponder.moveDown(_:)) where view.isCaretOnLastLine:
                return parent.model.moveFromTableCell(parent.cell, .down)
            case #selector(NSResponder.moveLeft(_:)) where selection.length == 0 && selection.location == 0:
                return parent.model.moveFromTableCell(parent.cell, .left)
            case #selector(NSResponder.moveRight(_:)) where selection.length == 0 && selection.location == length:
                return parent.model.moveFromTableCell(parent.cell, .right)
            default:
                return false
            }
        }

        /// Only web and mail links open; anything else is ignored.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            if let url, LinkValidator.isAllowed(url) { NSWorkspace.shared.open(url) }
            return true
        }
    }
}

private extension NSMutableAttributedString {
    func alignAll(_ alignment: NSTextAlignment) {
        enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: length)) { value, range, _ in
            let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.alignment = alignment
            addAttribute(.paragraphStyle, value: style, range: range)
        }
    }
}

private extension Dictionary where Key == NSAttributedString.Key, Value == Any {
    mutating func align(_ alignment: NSTextAlignment) {
        let style = ((self[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.alignment = alignment
        self[.paragraphStyle] = style
    }
}

final class TableCellNSTextView: NSTextView {
    weak var coordinator: TableCellView.Coordinator?
    /// Clipboard used for paste; tests substitute a private pasteboard.
    var pasteboard: NSPasteboard = .general
    private var cell: TableCellPosition? { coordinator?.parent?.cell }
    private var model: NoteEditorModel? { coordinator?.parent?.model }

    convenience init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        drawsBackground = false
        isRichText = true
        importsGraphics = false
        // Undo is note-wide and owned by the editor model.
        allowsUndo = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isContinuousSpellCheckingEnabled = true
        usesFindBar = false
        textContainerInset = TableCellView.inset
        isVerticallyResizable = false
        isHorizontallyResizable = false
        focusRingType = .none
        insertionPointColor = NSColor(SNColor.textPrimary)
        setAccessibilityRole(.textArea)
    }

    /// See `BlockNSTextView`: keeps text views from watching every view's frame.
    @objc(_setWatchingSuperviewClipView:)
    private func setWatchingSuperviewClipView(_ watching: Bool) {}

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .shift {
            insertText("\n", replacementRange: selectedRange())
            return
        }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, let cell, let model {
            let range = selectedRange()
            model.updateTableCellSelection(cell, range: range.location..<(range.location + range.length))
        }
        return accepted
    }

    // MARK: Undo (note-level, owned by the model)

    @objc func undo(_ sender: Any?) { model?.undo() }
    @objc func redo(_ sender: Any?) { model?.redo() }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): return model?.canUndo ?? false
        case #selector(redo(_:)): return model?.canRedo ?? false
        default: return super.validateUserInterfaceItem(item)
        }
    }

    // MARK: Inline formatting (menus and the formatting bar, through the responder chain)

    @objc func snToggleBold(_ sender: Any?) { toggle(.bold) }
    @objc func snToggleItalic(_ sender: Any?) { toggle(.italic) }
    @objc func snToggleUnderline(_ sender: Any?) { toggle(.underline) }
    @objc func snToggleStrikethrough(_ sender: Any?) { toggle(.strikethrough) }
    @objc func snToggleCode(_ sender: Any?) { toggle(.code) }
    @objc func snEditLink(_ sender: Any?) { NSSound.beep() }

    private func toggle(_ mark: InlineMark) {
        let range = selectedRange()
        if range.length > 0, let cell, let model {
            model.toggleTableCellMark(mark, at: cell, range: range.location..<(range.location + range.length))
            return
        }
        guard let style = coordinator?.lastStyle else { return }
        let current = RichTextAttributes.richText(from: NSAttributedString(string: "x", attributes: typingAttributes)).runs.first ?? TextRun("")
        var marks = current.marks
        if marks.contains(mark) { marks.remove(mark) } else { marks.insert(mark) }
        var typing = RichTextAttributes.attributes(marks: marks, link: nil, family: current.fontFamily, size: current.fontSize, style: style)
        typing.align(coordinator?.lastAlignment ?? .left)
        typingAttributes = typing
    }

    // MARK: Paste

    override func paste(_ sender: Any?) { performPaste(plainOnly: false) }
    override func pasteAsPlainText(_ sender: Any?) { performPaste(plainOnly: true) }

    private func performPaste(plainOnly: Bool) {
        // A picture (screenshot, copied image, image file): into the cell.
        if !plainOnly {
            let payload = ImageDrop.payload(from: pasteboard, ignoringText: true)
            if !payload.isEmpty { return putImage(payload) }
        }
        let template = RichTextAttributes.richText(from: NSAttributedString(string: "x", attributes: typingAttributes)).runs.first ?? TextRun("")
        guard let cell, let model,
              let paragraphs = PasteConverter.paragraphs(from: pasteboard, plainOnly: plainOnly, template: template) else { return }
        let range = selectedRange()
        model.pasteIntoTableCell(paragraphs.filter { $0.image == nil }, at: cell, range: range.location..<(range.location + range.length))
    }

    /// Every picture of a paste or drop is added to the cell.
    private func putImage(_ payload: ImageDrop.Payload) {
        guard let cell, let model else { return }
        Task { model.addTableCellImages(await ImageDrop.images(from: await ImageDrop.load(payload)), at: cell) }
    }

    // MARK: Picture drops

    private var isImageDrag = false

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + ImageDrop.pasteboardTypes.filter { !super.acceptableDragTypes.contains($0) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isImageDrag = ImageDrop.hasImages(sender.draggingPasteboard)
        return isImageDrag ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        isImageDrag ? .copy : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isImageDrag || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard isImageDrag else { return super.performDragOperation(sender) }
        let payload = ImageDrop.payload(from: sender.draggingPasteboard)
        guard !payload.isEmpty else { return false }
        putImage(payload)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if isImageDrag { isImageDrag = false } else { super.concludeDragOperation(sender) }
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isImageDrag = false
        super.draggingEnded(sender)
    }

    // MARK: Menu

    override func rightMouseDown(with event: NSEvent) {
        guard let cell, let model else { return super.rightMouseDown(with: event) }
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        RowMenu.show(TableMenu.cellEntries(cell: cell, model: model, textView: self), for: event) { _ in }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        super.mouseDown(with: event)
    }

    // MARK: Lines

    private var caretLineRect: (line: NSRect, used: NSRect)? {
        guard let layoutManager, let textContainer, !string.isEmpty else { return nil }
        let length = string.utf16.count
        let location = min(selectedRange().location, length)
        if location == length, string.hasSuffix("\n") {
            let extra = layoutManager.extraLineFragmentRect
            return (extra, layoutManager.usedRect(for: textContainer).union(extra))
        }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(location, length - 1))
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return (line, layoutManager.usedRect(for: textContainer).union(layoutManager.extraLineFragmentRect))
    }

    var isCaretOnFirstLine: Bool {
        guard let rects = caretLineRect else { return true }
        return rects.line.minY <= rects.used.minY + 0.5
    }

    var isCaretOnLastLine: Bool {
        guard let rects = caretLineRect else { return true }
        return rects.line.maxY >= rects.used.maxY - 0.5
    }

    // MARK: Size

    /// The widest paragraph on one line.
    func naturalWidth() -> CGFloat {
        guard let text = textStorage, text.length > 0 else { return 0 }
        if let cached = naturalWidthCache, cached.text.isEqual(to: text) { return cached.width }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 10_000, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var width: CGFloat = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, used, _, _, _ in
            width = max(width, used.width)
        }
        width = ceil(width) + 2 // room for the caret
        naturalWidthCache = (NSAttributedString(attributedString: text), width)
        return width
    }

    private var naturalWidthCache: (text: NSAttributedString, width: CGFloat)?

    func height(forWidth width: CGFloat, minimumLineHeight: CGFloat) -> CGFloat {
        guard let text = textStorage, text.length > 0, width > 0 else { return minimumLineHeight }
        if heightCacheText?.isEqual(to: text) != true {
            heightCache.removeAll()
            heightCacheText = NSAttributedString(attributedString: text)
        }
        if let cached = heightCache[width] { return cached }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container).union(layout.extraLineFragmentRect)
        let height = max(ceil(used.height), minimumLineHeight)
        if heightCache.count > 16 { heightCache.removeAll() }
        heightCache[width] = height
        return height
    }

    private var heightCache: [CGFloat: CGFloat] = [:]
    private var heightCacheText: NSAttributedString?

    // MARK: Focus

    private var pendingFocus: (offset: Int, length: Int)?

    /// Like `BlockNSTextView.focus`: applied once the view is in its window.
    func focus(atUTF16Offset offset: Int, length: Int = 0) {
        pendingFocus = (offset, length)
        DispatchQueue.main.async { [weak self] in self?.applyPendingFocus() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyPendingFocus()
    }

    private func applyPendingFocus() {
        guard let (offset, length) = pendingFocus, let window else { return }
        pendingFocus = nil
        window.makeFirstResponder(self)
        let total = string.utf16.count
        let location = min(max(offset, 0), total)
        setSelectedRange(NSRange(location: location, length: min(length, total - location)))
        scrollRangeToVisible(selectedRange())
    }
}
