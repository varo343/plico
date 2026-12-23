import Foundation
import Testing
@testable import SmartNotesKit

@Suite struct MarkdownDocumentTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func note(_ text: String, file: String = "Notes.md") -> Note {
        MarkdownDocument.note(from: text, fileName: file, createdAt: now, manualRank: "i")
    }

    @Test func titleComesFromTheOpeningHeadingAndHeadingsMoveUp() {
        let read = note("""
        # Release plan

        ## Goals
        Ship **tables**.

        ### Details
        - [ ] write tests
        - [x] build it
        """)
        #expect(read.title == "Release plan")
        #expect(read.blocks.map(\.type) == [.heading1, .paragraph, .heading2, .checklistItem, .checklistItem])
        #expect(read.blocks[1].content.runs.contains(TextRun("tables", marks: [.bold])))
        #expect(read.blocks[4].isChecked)
    }

    @Test func withSeveralTopHeadingsLevelsStayAndTheFileNameIsTheTitle() {
        let read = note("Intro\n\n# One\n\n# Two", file: "Meeting notes.markdown")
        #expect(read.title == "Meeting notes")
        #expect(read.blocks.map(\.type) == [.paragraph, .heading1, .heading1])
    }

    @Test func plicoExportReadsBackWithItsMetadata() throws {
        let original = Note(
            title: "Budget", createdAt: now, isPinned: true, priority: .high,
            plannedDate: LocalDay(isoString: "2026-12-22"), dueDate: LocalDay(isoString: "2026-12-31"), manualRank: "i",
            blocks: [
                NoteBlock(type: .heading1, rank: "a", content: RichText(plain: "Costs")),
                NoteBlock(type: .table, rank: "b", table: NoteTable(rows: [[RichText(plain: "Item"), RichText(plain: "€")],
                                                                          [RichText(plain: "Laptop"), RichText(plain: "1200")]])),
                NoteBlock(type: .bulletItem, rank: "c", content: RichText(plain: "first")),
                NoteBlock(type: .bulletItem, rank: "d", content: RichText(plain: "nested"), indentLevel: 1),
                NoteBlock(rank: "e", content: RichText(plain: "two\nlines")),
            ]
        )
        let read = note(NoteExport.markdown(original))
        #expect(read.title == "Budget")
        #expect(read.priority == .high && read.isPinned)
        #expect(read.plannedDate == original.plannedDate && read.dueDate == original.dueDate)
        #expect(read.blocks.map(\.type) == original.blocks.map(\.type))
        #expect(read.blocks[1].table == original.blocks[1].table)
        #expect(read.blocks[3].indentLevel == 1)
        #expect(read.blocks[4].content.plainText == "two\nlines")
    }

    @Test func wrappedParagraphsAreJoinedAndBlankLinesDropped() {
        let read = note("First line\nsame paragraph\n\n\nSecond  \nwith a break\n\n> quoted")
        #expect(read.blocks.map(\.content.plainText) == ["First line same paragraph", "Second\nwith a break", "quoted"])
        #expect(read.blocks.map(\.type) == [.paragraph, .paragraph, .quote])
    }

    @Test func underlinedHeadingsFrontMatterTitleAndLineEndings() {
        let setext = note("Title\r\n=====\r\n\r\nSection\r\n-------\r\nText")
        #expect(setext.title == "Title" && setext.blocks.map(\.type) == [.heading1, .paragraph])
        let titled = note("\u{FEFF}---\ntitle: \"From front matter\"\nauthor: me\n---\n# Heading\nBody")
        #expect(titled.title == "From front matter")
        #expect(titled.blocks.map(\.type) == [.heading1, .paragraph]) // the title isn't the heading here
    }

    @Test func droppedIntoANoteTheFileKeepsItsHeadings() {
        let blocks = MarkdownDocument.blocks(from: "---\ntitle: x\n---\n# Plan\n\nwrapped\nline\n\n| a |\n|---|\n| 1 |")
        #expect(blocks.map(\.type) == [.heading1, .paragraph, .table])
        #expect(blocks.map(\.content.plainText).prefix(2) == ["Plan", "wrapped line"])
        #expect(MarkdownDocument.isReadable(URL(fileURLWithPath: "/a/b.MD")) && MarkdownDocument.isReadable(URL(fileURLWithPath: "/a/b.txt")))
        #expect(!MarkdownDocument.isReadable(URL(fileURLWithPath: "/a/b.png")))
    }

    @Test func anEmptyFileIsAnEmptyNote() {
        let read = note("", file: "Empty.md")
        #expect(read.title == "Empty" && read.blocks.count == 1 && read.blocks[0].content.isEmpty)
    }
}
