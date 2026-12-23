import Foundation

/// Duplicating rows (the row menu, ⌥-drag). Pure functions on `Note`, like
/// the rest of BlockEditing.
extension BlockEditing {
    /// A copy of the block with a new ID: same kind, text, tag, nested text,
    /// picture, column and page.
    static func copy(of block: NoteBlock) -> NoteBlock {
        NoteBlock(
            type: block.type, rank: block.rank, content: block.content, isChecked: block.isChecked,
            indentLevel: block.indentLevel, tag: block.tag, detail: block.detail, column: block.column,
            image: block.image, imageWidth: block.imageWidth, table: block.table, page: block.page
        )
    }

    /// Duplicate: the copy goes right below the block. The caret goes to its end.
    public static func duplicate(_ note: Note, blockID: UUID) -> Result? {
        duplicate(note, blockID: blockID, relativeTo: blockID, placeAfter: true)
    }

    /// ⌥-drag: the copy goes before or after `targetID`, in that block's
    /// column; the original stays where it is.
    public static func duplicate(_ note: Note, blockID: UUID, relativeTo targetID: UUID, placeAfter: Bool) -> Result? {
        duplicate(note, blockIDs: [blockID], relativeTo: targetID, placeAfter: placeAfter)
    }

    /// ⌥-drag of several selected rows: copies of all of them, in their order.
    public static func duplicate(_ note: Note, blockIDs: [UUID], relativeTo targetID: UUID, placeAfter: Bool) -> Result? {
        let ids = Set(blockIDs)
        let copies = note.blocks.filter { ids.contains($0.id) }.map(copy(of:))
        guard !copies.isEmpty else { return nil }
        return insertBlocks(note, copies, relativeTo: targetID, placeAfter: placeAfter, replacingEmptyLine: false)
    }

    /// ⌥-drag beside the note: the copy goes to the end of `column` (starting it).
    public static func duplicate(_ note: Note, blockID: UUID, toColumn column: Int) -> Result? {
        duplicate(note, blockIDs: [blockID], toColumn: column)
    }

    public static func duplicate(_ note: Note, blockIDs: [UUID], toColumn column: Int) -> Result? {
        let ids = Set(blockIDs)
        let column = min(max(column, 0), NoteBlock.maxColumn)
        let copies = note.blocks.filter { ids.contains($0.id) }.map { block in
            var copy = copy(of: block)
            copy.column = column
            return copy
        }
        guard let last = copies.last else { return nil }
        var ordered = note.blocks
        let end = (ordered.lastIndex { $0.column <= column }).map { $0 + 1 } ?? 0
        ordered.insert(contentsOf: copies, at: end)
        var updated = note
        updated.blocks = renumbered(ordered)
        return Result(note: updated, focusBlockID: last.id, focusOffset: last.content.utf16Length)
    }

    /// Whole blocks as paragraphs, for Copy Row.
    public static func paragraphs(of note: Note, blockIDs: [UUID]) -> [PastedParagraph] {
        let ids = Set(blockIDs)
        return note.blocks.filter { ids.contains($0.id) }.map { block in
            PastedParagraph(type: block.type, content: block.content, indentLevel: block.indentLevel, isChecked: block.isChecked,
                            tag: block.tag, detail: block.detail.isEmpty ? nil : block.detail,
                            image: block.image, imageWidth: block.imageWidth, table: block.table)
        }
    }
}
