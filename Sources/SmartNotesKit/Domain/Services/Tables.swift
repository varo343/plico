import Foundation

// MARK: - Table blocks

/// One cell of a table block.
public struct TableCellPosition: Hashable, Sendable {
    public var blockID: UUID
    public var row: Int
    public var column: Int

    public init(blockID: UUID, row: Int, column: Int) {
        self.blockID = blockID
        self.row = row
        self.column = column
    }
}

/// Table block operations. Pure functions on `Note`, like the rest of BlockEditing.
extension BlockEditing {
    /// A table block placed before or after `targetID` (replacing it when it is
    /// an empty line). The caret goes to its first cell (see the editor model).
    public static func insertTable(_ note: Note, _ table: NoteTable, relativeTo targetID: UUID, placeAfter: Bool) -> Result? {
        insertBlocks(note, [NoteBlock(type: .table, rank: Rank.initial, table: table)], relativeTo: targetID, placeAfter: placeAfter)
    }

    /// Replaces a table block's grid; nil when nothing changes.
    public static func setTable(_ note: Note, blockID: UUID, to table: NoteTable) -> Note? {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }), note.blocks[index].type == .table,
              note.blocks[index].table != table else { return nil }
        var note = note
        note.blocks[index].table = table
        return note
    }
}

// MARK: - Markdown tables (GitHub Flavored Markdown)

/// Reading and writing pipe tables:
///
///     | Name | Qty |
///     | :--- | --: |
///     | Tea  |   2 |
///
/// A table is a header line, a delimiter line with as many cells (`---`,
/// `:---`, `:---:`, `---:` set the alignment), then every following line with a
/// pipe in it. `\|` is a pipe inside a cell; `<br>` a line break.
public enum MarkdownTable {
    /// The table starting at `lines[start]`, and how many lines it takes; nil
    /// when no table starts there.
    public static func parse(_ lines: [String], at start: Int, base: TextRun = TextRun("")) -> (table: NoteTable, lineCount: Int)? {
        guard start + 1 < lines.count, lines[start].contains("|"),
              let alignments = delimiterAlignments(lines[start + 1]) else { return nil }
        let header = cells(lines[start])
        guard header.count == alignments.count else { return nil }
        var rows = [header]
        var end = start + 2
        while end < lines.count {
            let line = lines[end]
            guard line.contains("|"), !line.trimmingCharacters(in: .whitespaces).isEmpty else { break }
            // Cells past the header's are dropped; missing ones are empty.
            rows.append(Array(cells(line).prefix(alignments.count)))
            end += 1
        }
        var richRows = rows.map { row in row.map { cell(from: $0, base: base) } }
        // Written by Plico for a table without a header row: an empty header.
        let hasHeader = !richRows[0].allSatisfy(\.isEmpty) || richRows.count == 1
        if !hasHeader { richRows.removeFirst() }
        return (NoteTable(rows: richRows, alignments: alignments, hasHeaderRow: hasHeader), end - start)
    }

    /// Whether `line` is a delimiter row (`| --- | :-: |`), with its alignments.
    static func delimiterAlignments(_ line: String) -> [NoteTable.Alignment]? {
        // "---" alone is a thematic break, not a table: a pipe is required.
        guard line.contains("-"), line.contains("|") else { return nil }
        let parts = cells(line)
        guard !parts.isEmpty else { return nil }
        var result: [NoteTable.Alignment] = []
        for part in parts {
            let cell = part.filter { $0 != " " }
            guard cell.firstMatch(of: /^:?-+:?$/) != nil else { return nil }
            let left = cell.hasPrefix(":")
            let right = cell.hasSuffix(":")
            result.append(left && right ? .center : (right ? .trailing : .leading))
        }
        return result
    }

    /// The cells of a table line: split at unescaped pipes, the outer pipes
    /// dropped, `\|` kept as an escape for the inline parser.
    static func cells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|"), !text.hasSuffix("\\|") { text.removeLast() }
        var result: [String] = []
        var current = ""
        var escaped = false
        for character in text {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                current.append(character)
                escaped = true
            } else if character == "|" {
                result.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        result.append(current)
        return result.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func cell(from text: String, base: TextRun) -> RichText {
        // `\|` is a pipe in the cell, inside code spans too (GFM); `<br>` is
        // how Markdown tables write a line break inside a cell.
        let lines = text.replacingOccurrences(of: "\\|", with: "|").replacing(/(?i)<br\s*\/?>/, with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        let parts = lines.map { MarkdownImport.inline(String($0).trimmingCharacters(in: .whitespaces), base: base) }
        guard var result = parts.first else { return .empty }
        for part in parts.dropFirst() {
            var newline = base
            newline.text = "\n"
            newline.link = nil
            result = result + RichText(runs: [newline]) + part
        }
        return result
    }

    /// The table as Markdown. A table without a header row gets an empty one,
    /// since Markdown requires it (and `parse` drops it again).
    public static func markdown(_ table: NoteTable, inline: (RichText) -> String) -> String {
        func line(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
        func text(_ cell: RichText) -> String {
            inline(cell)
                .replacingOccurrences(of: "  \n", with: "<br>")
                .replacingOccurrences(of: "\n", with: "<br>")
                .replacingOccurrences(of: "|", with: "\\|")
        }
        func cells(_ row: Int) -> [String] {
            table.rows[row].indices.map { column in
                let value = text(table.rows[row][column])
                let pictures = Array(repeating: "*[Image]*", count: table.images(row: row, column: column).count)
                return (pictures + (value.isEmpty ? [] : [value])).joined(separator: " ")
            }
        }
        let header = table.hasHeaderRow ? cells(0) : Array(repeating: "", count: table.columnCount)
        let delimiter = table.alignments.map { alignment -> String in
            switch alignment {
            case .leading: "---"
            case .center: ":---:"
            case .trailing: "---:"
            }
        }
        let body = (table.firstBodyRow..<table.rowCount).map { line(cells($0)) }
        return ([line(header), line(delimiter)] + body).joined(separator: "\n")
    }
}
