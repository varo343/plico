import Foundation

/// The grid of a table block (`BlockType.table`): rows of cells, each cell
/// rich text (soft line breaks allowed) and any number of pictures (up to
/// `maxImagesPerCell`), shown above the cell's text. With `hasHeaderRow` the first row
/// is the header: shown bold, never sorted, written as Markdown's header row.
///
/// Always rectangular, with at least one row and one column: every edit
/// goes through the mutating methods below, which keep it that way.
public struct NoteTable: Hashable, Sendable {
    public enum Alignment: String, Codable, CaseIterable, Sendable {
        case leading, center, trailing
    }

    public static let maxRows = 500
    public static let maxColumns = 30
    public static let maxImagesPerCell = 20

    public private(set) var rows: [[RichText]]
    /// One per column.
    public private(set) var alignments: [Alignment]
    public var hasHeaderRow: Bool
    /// Each cell's pictures, in order; same shape as `rows`, kept in step by
    /// every edit below.
    public private(set) var images: [[[NoteImage]]]

    public init(rows: [[RichText]], alignments: [Alignment] = [], hasHeaderRow: Bool = true, images: [[[NoteImage]]] = []) {
        let columns = min(max(rows.map(\.count).max() ?? 1, 1), Self.maxColumns)
        var grid = Array(rows.prefix(Self.maxRows)).map { row in
            Array(row.prefix(columns)) + Array(repeating: RichText.empty, count: max(0, columns - row.count))
        }
        if grid.isEmpty { grid = [Array(repeating: .empty, count: columns)] }
        self.rows = grid
        self.alignments = Array(alignments.prefix(columns)) + Array(repeating: .leading, count: max(0, columns - alignments.count))
        self.hasHeaderRow = hasHeaderRow
        self.images = grid.indices.map { row in
            let given = images.indices.contains(row) ? images[row].prefix(columns).map { Array($0.prefix(Self.maxImagesPerCell)) } : []
            return given + Array(repeating: [], count: columns - given.count)
        }
    }

    /// A new, empty table: a header row plus `rows - 1` body rows.
    public static func empty(rows: Int = 3, columns: Int = 3) -> NoteTable {
        NoteTable(rows: Array(repeating: Array(repeating: .empty, count: max(columns, 1)), count: max(rows, 1)))
    }

    public var rowCount: Int { rows.count }
    public var columnCount: Int { alignments.count }

    /// Index of the first row that isn't the header.
    public var firstBodyRow: Int { hasHeaderRow ? 1 : 0 }

    public func isHeader(row: Int) -> Bool { hasHeaderRow && row == 0 }

    public subscript(row: Int, column: Int) -> RichText {
        get { rows.indices.contains(row) && alignments.indices.contains(column) ? rows[row][column] : .empty }
        set {
            guard rows.indices.contains(row), alignments.indices.contains(column) else { return }
            rows[row][column] = newValue
        }
    }

    /// Every cell's text, a tab between cells and a line per row (search, previews).
    public var plainText: String {
        rows.map { row in row.map { $0.plainText.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t") }
            .joined(separator: "\n")
    }

    public var isBlank: Bool { rows.allSatisfy { $0.allSatisfy(\.isEmpty) } && !hasImages }

    public var hasImages: Bool { images.contains { $0.contains { !$0.isEmpty } } }

    public func images(row: Int, column: Int) -> [NoteImage] {
        images.indices.contains(row) && alignments.indices.contains(column) ? images[row][column] : []
    }

    /// Adds pictures after the cell's others (up to `maxImagesPerCell`).
    public mutating func addImages(_ added: [NoteImage], row: Int, column: Int) {
        guard images.indices.contains(row), alignments.indices.contains(column) else { return }
        images[row][column] = Array((images[row][column] + added).prefix(Self.maxImagesPerCell))
    }

    /// Takes one picture out of a cell.
    public mutating func removeImage(_ id: UUID, row: Int, column: Int) {
        guard images.indices.contains(row), alignments.indices.contains(column) else { return }
        images[row][column].removeAll { $0.id == id }
    }

    /// Takes every picture out of a cell.
    public mutating func removeImages(row: Int, column: Int) {
        guard images.indices.contains(row), alignments.indices.contains(column) else { return }
        images[row][column] = []
    }

    // MARK: Rows

    /// An empty row at `index` (clamped); nothing past `maxRows`.
    public mutating func insertRow(at index: Int) {
        guard rowCount < Self.maxRows else { return }
        let position = min(max(index, 0), rowCount)
        rows.insert(Array(repeating: .empty, count: columnCount), at: position)
        images.insert(Array(repeating: [], count: columnCount), at: position)
    }

    /// The last row can't go (a table keeps one); delete the table instead.
    public mutating func removeRow(at index: Int) {
        guard rowCount > 1, rows.indices.contains(index) else { return }
        rows.remove(at: index)
        images.remove(at: index)
    }

    /// Swaps a row with its neighbour above (`-1`) or below (`1`). The header
    /// row stays first: body rows don't move above it, nor it below them.
    @discardableResult
    public mutating func moveRow(_ index: Int, by offset: Int) -> Bool {
        let target = index + offset
        guard abs(offset) == 1, rows.indices.contains(index), rows.indices.contains(target),
              !isHeader(row: index), !isHeader(row: target) else { return false }
        rows.swapAt(index, target)
        images.swapAt(index, target)
        return true
    }

    // MARK: Columns

    public mutating func insertColumn(at index: Int) {
        guard columnCount < Self.maxColumns else { return }
        let position = min(max(index, 0), columnCount)
        for row in rows.indices {
            rows[row].insert(.empty, at: position)
            images[row].insert([], at: position)
        }
        alignments.insert(.leading, at: position)
    }

    /// The last column can't go (a table keeps one).
    public mutating func removeColumn(at index: Int) {
        guard columnCount > 1, alignments.indices.contains(index) else { return }
        for row in rows.indices {
            rows[row].remove(at: index)
            images[row].remove(at: index)
        }
        alignments.remove(at: index)
    }

    @discardableResult
    public mutating func moveColumn(_ index: Int, by offset: Int) -> Bool {
        let target = index + offset
        guard abs(offset) == 1, alignments.indices.contains(index), alignments.indices.contains(target) else { return false }
        for row in rows.indices {
            rows[row].swapAt(index, target)
            images[row].swapAt(index, target)
        }
        alignments.swapAt(index, target)
        return true
    }

    public mutating func setAlignment(_ alignment: Alignment, column: Int) {
        guard alignments.indices.contains(column) else { return }
        alignments[column] = alignment
    }

    // MARK: Sorting

    /// Sorts the body rows by one column's text: numbers by value ("9" before
    /// "10"), words alphabetically, ignoring case and accents. Empty cells go
    /// last either way. Stable; the header row stays first.
    public mutating func sortRows(byColumn column: Int, ascending: Bool = true) {
        guard alignments.indices.contains(column) else { return }
        let body = Array(rows[firstBodyRow...].enumerated())
        let bodyImages = Array(images[firstBodyRow...])
        let sorted = body.sorted { lhs, rhs in
            let a = lhs.element[column].plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            let b = rhs.element[column].plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if a.isEmpty != b.isEmpty { return b.isEmpty }
            let order = Self.compare(a, b)
            if order == .orderedSame { return lhs.offset < rhs.offset }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
        rows.replaceSubrange(firstBodyRow..., with: sorted.map(\.element))
        images.replaceSubrange(firstBodyRow..., with: sorted.map { bodyImages[$0.offset] })
    }

    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        if let x = number(a), let y = number(b) {
            return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
        }
        return a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .numeric], range: nil, locale: .current)
    }

    /// "1,5", "1.5", "-3", "42%", "€ 10": a number when the cell is only that.
    private static func number(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " %€$£").union(.whitespaces))
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isNumber || ".,-+".contains($0) }) else { return nil }
        return Double(trimmed.replacingOccurrences(of: ",", with: "."))
    }
}

extension NoteTable: Codable {
    private enum CodingKeys: String, CodingKey {
        case version, rows, alignments, header
        /// Pictures, a list per cell.
        case cellImages
        /// One picture per cell (the first builds with pictures in cells): still read.
        case images
    }

    public static let currentVersion = 1

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else { throw RichTextCodingError.unsupportedVersion(version) }
        self.init(
            rows: try c.decode([[RichText]].self, forKey: .rows),
            alignments: try c.decodeIfPresent([Alignment].self, forKey: .alignments) ?? [],
            hasHeaderRow: try c.decodeIfPresent(Bool.self, forKey: .header) ?? true,
            images: try c.decodeIfPresent([[[NoteImage]]].self, forKey: .cellImages)
                ?? (try c.decodeIfPresent([[NoteImage?]].self, forKey: .images))?.map { $0.map { $0.map { [$0] } ?? [] } }
                ?? []
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(rows, forKey: .rows)
        try c.encode(alignments, forKey: .alignments)
        try c.encode(hasHeaderRow, forKey: .header)
        if hasImages { try c.encode(images, forKey: .cellImages) }
    }

    public func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func decode(from data: Data) throws -> NoteTable {
        try JSONDecoder().decode(NoteTable.self, from: data)
    }
}
