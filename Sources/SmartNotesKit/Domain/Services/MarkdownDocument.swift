import Foundation

/// A Markdown file read as a note: opened from Finder, dropped on the note
/// list or picked with File ▸ Open Markdown…
///
/// - The title is the front matter's `title`, else a `#` heading that opens
///   the file, else the file's name. When the file's `#` is its title, `##` is
///   Heading 1, `###` Heading 2 and so on: Plico's own Markdown export reads
///   back as it was written.
/// - Front matter as written by Plico's export (`priority`, `planned`, `due`,
///   `pinned`) sets the note's metadata; other keys are ignored.
/// - Blank lines separate blocks and aren't kept; lines of one paragraph
///   wrapped in the file are joined again (a line ending in two spaces or `\`
///   is a line break inside it).
/// - Tables, lists, checklists, quotes, code and inline formatting as when
///   pasting Markdown (see `MarkdownImport`).
public enum MarkdownDocument {
    public static let fileExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]
    /// Larger files are refused rather than freezing the editor.
    public static let maxBytes = 5_000_000

    public struct Metadata: Equatable, Sendable {
        public var title: String?
        public var priority: Priority = .none
        public var plannedDate: LocalDay?
        public var dueDate: LocalDay?
        public var isPinned = false
    }

    /// The note for a file's text. `fileName` is the fallback title.
    public static func note(from text: String, fileName: String, createdAt: Date, manualRank: String) -> Note {
        let (metadata, body) = frontMatter(normalized(text))
        var lines = setextHeadings(body.components(separatedBy: "\n"))
        var title = metadata.title
        // A "#" heading opening the file is its title.
        if title == nil, let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           let match = lines[first].firstMatch(of: /^#[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$/) {
            title = MarkdownImport.inline(String(match.1)).plainText
            lines.remove(at: first)
        }
        // Only when it was the file's single "#": its other headings move up a level.
        let offset = metadata.title == nil && title != nil && !hasLevelOneHeading(lines) ? 1 : 0
        let paragraphs = MarkdownImport.paragraphs(joinedParagraphs(lines).joined(separator: "\n"), headingOffset: offset)
            .map(restoringLineBreaks)
            .filter { !($0.type == .paragraph && $0.content.isEmpty) }
        let ranks = Rank.evenlySpaced(max(paragraphs.count, 1))
        var blocks = zip(paragraphs, ranks).map { paragraph, rank in
            var block = BlockEditing.block(from: paragraph)
            block.rank = rank
            return block
        }
        if blocks.isEmpty { blocks = [NoteBlock(rank: Rank.initial)] }
        let fallback = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        return Note(
            title: title ?? fallback,
            createdAt: createdAt,
            isPinned: metadata.isPinned,
            priority: metadata.priority,
            plannedDate: metadata.plannedDate,
            dueDate: metadata.dueDate,
            manualRank: manualRank,
            blocks: blocks
        )
    }

    /// A file's text as blocks to put into a note: as written (no title taken
    /// out, headings at their own level), front matter left out.
    public static func blocks(from text: String) -> [NoteBlock] {
        let (_, body) = frontMatter(normalized(text))
        let lines = setextHeadings(body.components(separatedBy: "\n"))
        return MarkdownImport.paragraphs(joinedParagraphs(lines).joined(separator: "\n"))
            .map(restoringLineBreaks)
            .filter { !($0.type == .paragraph && $0.content.isEmpty) }
            .map { BlockEditing.block(from: $0) }
    }

    /// Files Plico reads as Markdown (plain text included).
    public static func isReadable(_ url: URL) -> Bool {
        url.isFileURL && (fileExtensions.contains(url.pathExtension.lowercased()) || url.pathExtension.lowercased() == "txt")
    }

    /// Reads a file's text (UTF-8, else whatever encoding the file declares or
    /// Foundation detects). Nil when it is too large or not text.
    public static func text(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), data.count <= maxBytes else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        var encoding = String.Encoding.utf8
        return try? String(contentsOf: url, usedEncoding: &encoding)
    }

    static func normalized(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    /// `---` … `---` at the very start of the file.
    static func frontMatter(_ text: String) -> (Metadata, String) {
        var metadata = Metadata()
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().prefix(60).firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) })
        else { return (metadata, text) }
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            switch key {
            case "title": metadata.title = value.isEmpty ? nil : value
            case "priority": metadata.priority = Priority(rawValue: value.lowercased()) ?? .none
            case "planned": metadata.plannedDate = LocalDay(isoString: value)
            case "due": metadata.dueDate = LocalDay(isoString: value)
            case "pinned": metadata.isPinned = value.lowercased() == "true"
            default: break
            }
        }
        return (metadata, lines[(end + 1)...].joined(separator: "\n"))
    }

    /// "Title" over "=====" is "# Title"; over "-----", "## Title".
    static func setextHeadings(_ lines: [String]) -> [String] {
        var result: [String] = []
        var inFence = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle() }
            if !inFence, trimmed.count >= 2, let marker = trimmed.first, marker == "=" || marker == "-",
               trimmed.allSatisfy({ $0 == marker }), let previous = result.last,
               !previous.trimmingCharacters(in: .whitespaces).isEmpty, isPlainText(previous) {
                result[result.count - 1] = (marker == "=" ? "# " : "## ") + previous.trimmingCharacters(in: .whitespaces)
                continue
            }
            result.append(line)
        }
        return result
    }

    private static func hasLevelOneHeading(_ lines: [String]) -> Bool {
        var inFence = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle() }
            if !inFence, trimmed.firstMatch(of: /^#[ \t]+\S/) != nil { return true }
        }
        return false
    }

    /// Stands for a line break inside a paragraph until the blocks are made
    /// (the importer splits blocks at newlines).
    private static let lineBreak = "\u{2028}"

    /// Joins the lines of each plain paragraph. Lists, headings, quotes,
    /// tables and code keep their own lines.
    static func joinedParagraphs(_ lines: [String]) -> [String] {
        var result: [String] = []
        var inFence = false
        var canContinue = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                result.append(line)
                canContinue = false
                continue
            }
            let isPlain = !inFence && !trimmed.isEmpty && isPlainText(line)
            if isPlain, canContinue, let previous = result.last {
                let hardBreak = previous.hasSuffix("  ") || previous.hasSuffix("\\")
                var head = previous
                while head.hasSuffix(" ") { head.removeLast() }
                if head.hasSuffix("\\") { head.removeLast() }
                result[result.count - 1] = head + (hardBreak ? lineBreak : " ") + trimmed
            } else {
                result.append(line)
            }
            canContinue = isPlain
        }
        return result
    }

    private static func isPlainText(_ line: String) -> Bool {
        let body = line.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("    ") || line.hasPrefix("\t") { return false }
        if body.contains("|") { return false }
        if body.firstMatch(of: /^(?:#{1,6}[ \t]|>|[-*+•][ \t]|\d{1,9}[.)][ \t])/) != nil { return false }
        let compact = body.filter { $0 != " " }
        if compact.count >= 3, let first = compact.first, "-*_=".contains(first), compact.allSatisfy({ $0 == first }) { return false }
        return true
    }

    private static func restoringLineBreaks(_ paragraph: PastedParagraph) -> PastedParagraph {
        guard paragraph.content.plainText.contains(lineBreak) else { return paragraph }
        var paragraph = paragraph
        paragraph.content = RichText(runs: paragraph.content.runs.map { run in
            var run = run
            run.text = run.text.replacingOccurrences(of: lineBreak, with: "\n")
            return run
        })
        return paragraph
    }
}
