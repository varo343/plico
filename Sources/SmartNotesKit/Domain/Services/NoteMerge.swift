import Foundation

/// Puts together two people's changes to a shared note, from the version both
/// started from. Rows are compared whole: a row only one side changed takes
/// that side's change; a row both changed keeps this Mac's (it's the one being
/// typed in, and it's sent next). A row one side deleted goes, unless the
/// other side changed it.
public enum NoteMerge {
    public static func merge(base: NoteDocument, local: NoteDocument, remote: NoteDocument) -> NoteDocument {
        if local == base { return remote }
        if remote == base || remote == local { return local }

        let baseBlocks = Dictionary(base.blocks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let remoteBlocks = Dictionary(remote.blocks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var merged: [NoteDocument.Block] = []
        var seen = Set<UUID>()

        for mine in local.blocks where seen.insert(mine.id).inserted {
            let original = baseBlocks[mine.id]
            switch (original, remoteBlocks[mine.id]) {
            case (_, let theirs?):
                merged.append(mine == original ? theirs : mine)
            case (nil, nil):
                merged.append(mine) // Added here.
            case (let original?, nil):
                if mine != original { merged.append(mine) } // Deleted there, but changed here.
            }
        }
        for theirs in remote.blocks where seen.insert(theirs.id).inserted {
            if let original = baseBlocks[theirs.id] {
                if theirs != original { merged.append(theirs) } // Deleted here, but changed there.
            } else {
                merged.append(theirs) // Added there.
            }
        }

        let title = local.title == base.title ? remote.title : local.title
        return NoteDocument(title: title, documentBlocks: tidy(merged))
    }

    /// Reading order, pages numbered without gaps (a page one side emptied
    /// while the other added to another), and no two rows on the same rank.
    static func tidy(_ blocks: [NoteDocument.Block]) -> [NoteDocument.Block] {
        let pages = Set(blocks.map { $0.page ?? 0 }).sorted()
        let renumbered = Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($1, $0) })
        var sorted = blocks.map { block in
            var block = block
            let page = renumbered[block.page ?? 0] ?? 0
            block.page = page == 0 ? nil : page
            return block
        }
        .sorted { ($0.page ?? 0, $0.column ?? 0, $0.rank, $0.id.uuidString) < ($1.page ?? 0, $1.column ?? 0, $1.rank, $1.id.uuidString) }
        if Set(sorted.map(\.rank)).count != sorted.count {
            for (index, rank) in zip(sorted.indices, Rank.evenlySpaced(sorted.count)) { sorted[index].rank = rank }
        }
        return sorted
    }
}
