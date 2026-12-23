import Foundation

/// A note's title and blocks as one JSON document, for its version history
/// and its shared copy on Plico Cloud. Pictures are named by ID only: their
/// bytes are kept once beside the documents (history) or uploaded once
/// (cloud), however many versions show them.
public struct NoteDocument: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var title: String
    public var blocks: [Block]

    public struct Block: Codable, Equatable, Sendable {
        public var id: UUID
        public var type: BlockType
        public var rank: String
        public var content: RichText
        public var checked: Bool?
        public var indent: Int?
        public var tag: BlockTag?
        public var detail: RichText?
        public var column: Int?
        public var page: Int?
        public var image: UUID?
        public var imageWidth: Double?
        public var table: Grid?
    }

    /// A table block's grid; its cells' pictures by ID.
    public struct Grid: Codable, Equatable, Sendable {
        public var rows: [[RichText]]
        public var alignments: [NoteTable.Alignment]
        public var header: Bool
        public var cellImages: [[[UUID]]]?
    }

    public init(title: String, blocks: [NoteBlock]) {
        self.title = title
        self.blocks = Note.ordered(blocks).map(Self.block)
    }

    public init(_ note: Note) {
        self.init(title: note.title, blocks: note.blocks)
    }

    /// Every picture the note shows, by ID.
    public static func images(in blocks: [NoteBlock]) -> [UUID: NoteImage] {
        var images: [UUID: NoteImage] = [:]
        for block in blocks {
            if let image = block.image { images[image.id] = image }
            for row in block.table?.images ?? [] {
                for cell in row { for image in cell { images[image.id] = image } }
            }
        }
        return images
    }

    /// The IDs of the pictures this document shows.
    public var imageIDs: Set<UUID> {
        var ids = Set<UUID>()
        for block in blocks {
            if let image = block.image { ids.insert(image) }
            for row in block.table?.cellImages ?? [] { for cell in row { ids.formUnion(cell) } }
        }
        return ids
    }

    /// The blocks back, with their pictures from `image`. A picture it can't
    /// find is left out (an image block keeps its caption).
    public func noteBlocks(image: (UUID) -> NoteImage?) -> [NoteBlock] {
        Note.ordered(blocks.map { block in
            var table: NoteTable?
            if let grid = block.table {
                let images = (grid.cellImages ?? []).map { row in row.map { cell in cell.compactMap(image) } }
                table = NoteTable(rows: grid.rows, alignments: grid.alignments, hasHeaderRow: grid.header, images: images)
            }
            return NoteBlock(
                id: block.id, type: block.type, rank: block.rank, content: block.content,
                isChecked: block.checked ?? false, indentLevel: block.indent ?? 0, tag: block.tag,
                detail: block.detail ?? .empty, column: block.column ?? 0, image: block.image.flatMap(image),
                imageWidth: block.imageWidth, table: table, page: block.page ?? 0
            )
        })
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Envelope(version: Self.currentVersion, title: title, blocks: blocks))
    }

    public static func decode(_ data: Data) throws -> NoteDocument {
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.version == currentVersion else { throw RichTextCodingError.unsupportedVersion(envelope.version) }
        return NoteDocument(title: envelope.title, documentBlocks: envelope.blocks)
    }

    init(title: String, documentBlocks: [Block]) {
        self.title = title
        self.blocks = documentBlocks
    }

    private struct Envelope: Codable {
        var version: Int
        var title: String
        var blocks: [Block]
    }

    private static func block(_ block: NoteBlock) -> Block {
        Block(
            id: block.id, type: block.type, rank: block.rank, content: block.content,
            checked: block.isChecked ? true : nil, indent: block.indentLevel == 0 ? nil : block.indentLevel,
            tag: block.tag, detail: block.detail.isEmpty ? nil : block.detail,
            column: block.column == 0 ? nil : block.column, page: block.page == 0 ? nil : block.page,
            image: block.image?.id, imageWidth: block.image == nil ? nil : block.imageWidth,
            table: block.type == .table ? block.table.map { table in
                Grid(rows: table.rows, alignments: table.alignments, header: table.hasHeaderRow,
                     cellImages: table.hasImages ? table.images.map { $0.map { $0.map(\.id) } } : nil)
            } : nil
        )
    }
}
