import CoreGraphics
import Foundation
import Testing
@testable import SmartNotesKit

/// Moving several rows at once, as pure functions.
@Suite struct GroupMoveTests {
    private func note(_ texts: [String], columns: [Int]? = nil) -> Note {
        let blocks = texts.enumerated().map { index, text in
            NoteBlock(rank: Rank.evenlySpaced(texts.count)[index], content: RichText(plain: text), column: columns?[index] ?? 0)
        }
        return Note(createdAt: .now, manualRank: "i", blocks: blocks)
    }

    private func texts(_ note: Note) -> [String] { note.blocks.map(\.content.plainText) }

    @Test func selectedRowsMoveTogetherInTheirOrder() throws {
        let note = note(["A", "B", "C", "D", "E"])
        let ids = note.blocks.map(\.id)
        let down = try #require(BlockEditing.move(note, blockIDs: [ids[0], ids[1]], relativeTo: ids[3], placeAfter: true))
        #expect(texts(down) == ["C", "D", "A", "B", "E"])
        let up = try #require(BlockEditing.move(note, blockIDs: [ids[3], ids[4]], relativeTo: ids[0], placeAfter: false))
        #expect(texts(up) == ["D", "E", "A", "B", "C"])
        // Next to themselves, or onto one of them: nothing changes.
        #expect(BlockEditing.move(note, blockIDs: [ids[1], ids[2]], relativeTo: ids[0], placeAfter: true) == nil)
        #expect(BlockEditing.move(note, blockIDs: [ids[1], ids[2]], relativeTo: ids[2], placeAfter: true) == nil)
    }

    @Test func selectedRowsTakeTheTargetsColumn() throws {
        let note = note(["A", "B", "C", "R"], columns: [0, 0, 0, 1])
        let ids = note.blocks.map(\.id)
        let moved = try #require(BlockEditing.move(note, blockIDs: [ids[0], ids[1]], relativeTo: ids[3], placeAfter: true))
        #expect(texts(moved) == ["C", "R", "A", "B"])
        #expect(moved.blocks.map(\.column) == [0, 1, 1, 1])
    }

    @Test func optionDragCopiesEverySelectedRow() throws {
        let note = note(["A", "B", "C"])
        let ids = note.blocks.map(\.id)
        let result = try #require(BlockEditing.duplicate(note, blockIDs: [ids[0], ids[1]], relativeTo: ids[2], placeAfter: true))
        #expect(texts(result.note) == ["A", "B", "C", "A", "B"])
        #expect(Set(result.note.blocks.map(\.id)).count == 5 && result.focusBlockID == result.note.blocks[4].id)
        let column = try #require(BlockEditing.duplicate(note, blockIDs: [ids[1], ids[2]], toColumn: 1))
        #expect(texts(column.note) == ["A", "B", "C", "B", "C"] && column.note.blocks.map(\.column) == [0, 0, 0, 1, 1])
    }

    @Test func dropTargetsAndPreviewForAGroup() {
        let ids = (0..<5).map { _ in UUID() }
        let frames = ids.enumerated().map { (id: $1, frame: CGRect(x: 0, y: CGFloat($0) * 20, width: 100, height: 20)) }
        let group = [ids[1], ids[2]]
        // Over D's lower half: after D.
        let target = DropResolver.target(pointerY: 75, frames: frames, dragged: group)
        #expect(target == DropResolver.Target(id: ids[3], placeAfter: true))
        #expect(DropResolver.finalOrder(ids, dragged: group, target: target) == [ids[0], ids[3], ids[1], ids[2], ids[4]])
        // D slides up by the group's height; A and E stay; the dragged rows follow the pointer.
        #expect(DropResolver.previewOffset(of: ids[3], order: ids, dragged: group, target: target, gap: 44) == -44)
        #expect(DropResolver.previewOffset(of: ids[0], order: ids, dragged: group, target: target, gap: 44) == 0)
        #expect(DropResolver.previewOffset(of: ids[4], order: ids, dragged: group, target: target, gap: 44) == 0)
        #expect(DropResolver.previewOffset(of: ids[1], order: ids, dragged: group, target: target, gap: 44) == 0)
        // Just below A or just above D is where the group already is.
        #expect(DropResolver.target(pointerY: 15, frames: frames, dragged: group) == nil)
        #expect(DropResolver.target(pointerY: 62, frames: frames, dragged: group) == nil)
    }
}

/// Clicking a row's grip, and dragging the selected rows.
@MainActor
@Suite struct RowSelectionModelTests {
    private func makeEditor(_ texts: [String]) throws -> NoteEditorModel {
        let deps = try AppDependencies.inMemory()
        let blocks = texts.enumerated().map { index, text in
            NoteBlock(rank: Rank.evenlySpaced(texts.count)[index], content: RichText(plain: text))
        }
        let note = Note(createdAt: .now, manualRank: "i", blocks: blocks)
        try deps.notes.save(note)
        return NoteEditorModel(note: note, repository: deps.notes, autosaveDelay: .seconds(60))
    }

    @Test func clickingTheGripSelectsTheWholeRowAndShowsTheFormattingBar() throws {
        let editor = try makeEditor(["Write the plan", ""])
        let ids = editor.note.blocks.map(\.id)
        #expect(!editor.showsFormatting)
        editor.selectRow(ids[0])
        #expect(editor.selectedRowIDs == [ids[0]] && editor.showsFormatting)
        #expect(editor.focusRequest?.blockID == ids[0] && editor.focusRequest?.offset == 0 && editor.focusRequest?.length == 14)
        // The text view reports the whole row selected: it stays a row selection.
        editor.updateSelection(blockID: ids[0], range: 0..<14)
        #expect(editor.selectedRowIDs == [ids[0]])
        // Clicking into its text ends it.
        editor.updateSelection(blockID: ids[0], range: 3..<3)
        #expect(editor.selectedRowIDs.isEmpty && !editor.showsFormatting)
        // An empty row still shows selected, with the bar.
        editor.selectRow(ids[1])
        editor.updateSelection(blockID: ids[1], range: 0..<0)
        #expect(editor.selectedRowIDs == [ids[1]] && editor.showsFormatting)
    }

    @Test func leavingTheRowEndsItsSelection() throws {
        let editor = try makeEditor(["A", "B", "C"])
        let ids = editor.note.blocks.map(\.id)
        editor.selectRow(ids[0])
        editor.blockLostFocus(ids[1]) // another row's text: not this selection
        #expect(editor.selectedRowIDs == [ids[0]])
        editor.blockLostFocus(ids[0]) // the caret left the selected row (e.g. into the list)
        #expect(editor.selectedRowIDs.isEmpty && !editor.showsFormatting)
        editor.selectRow(ids[0])
        editor.selectRow(ids[2], extending: true)
        editor.blockLostFocus(ids[1])
        #expect(editor.selectedRowIDs.isEmpty && editor.rangeSelection == nil)
    }

    @Test func shiftClickSelectsTheRowsInBetween() throws {
        let editor = try makeEditor(["A", "B", "C", "D"])
        let ids = editor.note.blocks.map(\.id)
        editor.selectRow(ids[1])
        editor.selectRow(ids[3], extending: true)
        #expect(editor.selectedRowIDs == Array(ids[1...3]))
        #expect(editor.rangeSegments.map(\.blockID) == Array(ids[1...3]))
        #expect(editor.rangeSegments.map(\.range) == [0..<1, 0..<1, 0..<1])
        // Upwards from the same row.
        editor.selectRow(ids[0], extending: true)
        #expect(editor.selectedRowIDs == Array(ids[0...1]))
        // Ending the selection ends the row selection too.
        editor.clearRangeSelection()
        #expect(editor.selectedRowIDs.isEmpty)
    }

    @Test func draggingASelectedRowMovesEverySelectedRow() throws {
        let editor = try makeEditor(["A", "B", "C", "D", "E"])
        let ids = editor.note.blocks.map(\.id)
        editor.selectRow(ids[0])
        editor.selectRow(ids[1], extending: true)
        #expect(editor.dragGroup(for: ids[1]) == [ids[0], ids[1]])
        #expect(editor.dragGroup(for: ids[3]) == [ids[3]]) // a row outside the selection moves alone
        editor.moveBlocks(editor.dragGroup(for: ids[0]), relativeTo: ids[3], placeAfter: true)
        #expect(editor.note.blocks.map(\.content.plainText) == ["C", "D", "A", "B", "E"])
        #expect(editor.selectedRowIDs == [ids[0], ids[1]]) // still selected
        editor.undo()
        #expect(editor.note.blocks.map(\.content.plainText) == ["A", "B", "C", "D", "E"]) // one undo step
    }

    @Test func aTextSelectionAcrossRowsDragsThemTogether() throws {
        let editor = try makeEditor(["One", "Two", "Three", "Four"])
        let ids = editor.note.blocks.map(\.id)
        editor.setRangeSelection(anchor: BlockPosition(blockID: ids[1], offset: 1), focus: BlockPosition(blockID: ids[2], offset: 2))
        let group = editor.dragGroup(for: ids[2])
        #expect(group == [ids[1], ids[2]])
        editor.moveBlocks(group, relativeTo: ids[0], placeAfter: false)
        #expect(editor.note.blocks.map(\.content.plainText) == ["Two", "Three", "One", "Four"])
        #expect(editor.rangeSegments.map(\.blockID) == [ids[1], ids[2]]) // the selection holds
        editor.duplicateBlocks(group, relativeTo: ids[3], placeAfter: true)
        #expect(editor.note.blocks.map(\.content.plainText) == ["Two", "Three", "One", "Four", "Two", "Three"])
    }
}

/// Dragging a note into Pinned, or out of it.
@MainActor
@Suite struct PinByDragTests {
    private func makeModel() throws -> NotesModel {
        let deps = try AppDependencies.inMemory(seedSampleData: true, now: Date(timeIntervalSince1970: 1_790_000_000))
        let model = NotesModel(repository: deps.notes, settings: deps.settings, autosaveDelay: .seconds(60))
        model.load()
        return model
    }

    @Test func draggingIntoPinnedPinsItWhereItIsDropped() throws {
        let model = try makeModel()
        let pinned = model.groups.pinned.map(\.id)
        let note = try #require(model.groups.others.last?.id)
        let target = try #require(pinned.first)
        model.moveNote(note, pinned: true, relativeTo: target, placeAfter: true)
        #expect(model.isPinned(note))
        #expect(model.groups.pinned.map(\.id) == [target, note] + pinned.dropFirst())
        #expect(!model.groups.others.contains { $0.id == note })
    }

    @Test func draggingOutOfPinnedUnpinsIt() throws {
        let model = try makeModel()
        let pinned = try #require(model.groups.pinned.first?.id)
        let others = model.groups.others.map(\.id)
        model.moveNote(pinned, pinned: false, relativeTo: others[1], placeAfter: false)
        #expect(!model.isPinned(pinned))
        #expect(model.groups.others.map(\.id) == [others[0], pinned] + others.dropFirst())
    }

    @Test func droppingOnThePinZonePinsItFirst() throws {
        let model = try makeModel()
        let pinned = model.groups.pinned.map(\.id)
        let note = try #require(model.groups.others.first?.id)
        model.moveNote(note, pinned: true, relativeTo: pinned.first, placeAfter: false)
        #expect(model.groups.pinned.map(\.id) == [note] + pinned)
        // With nothing pinned yet: it simply becomes the pinned note.
        for id in model.groups.pinned.map(\.id) { model.togglePin(id) }
        let other = try #require(model.groups.others.last?.id)
        model.moveNote(other, pinned: true, relativeTo: nil, placeAfter: false)
        #expect(model.groups.pinned.map(\.id) == [other])
    }

    @Test func outsideManualSortTheShownOrderIsKept() throws {
        let model = try makeModel()
        model.sortMode = .title
        let shownOthers = model.groups.others.map(\.id)
        let pinned = try #require(model.groups.pinned.first?.id)
        model.moveNote(shownOthers[0], pinned: true, relativeTo: pinned, placeAfter: true)
        #expect(model.sortMode == .manual)
        #expect(model.groups.others.map(\.id) == Array(shownOthers.dropFirst()))
        #expect(model.groups.pinned.map(\.id).prefix(2) == [pinned, shownOthers[0]])
    }

    @Test func ignoredWhileSearching() throws {
        let model = try makeModel()
        let note = try #require(model.groups.others.first?.id)
        model.searchQuery = "a"
        model.moveNote(note, pinned: true, relativeTo: nil, placeAfter: false)
        model.searchQuery = ""
        #expect(!model.isPinned(note))
    }
}
