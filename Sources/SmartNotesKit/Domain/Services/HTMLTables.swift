import Foundation

/// Tables in pasted HTML (a table copied from a rendered chat answer, a web
/// page, Numbers or Excel) as table blocks. The HTML around them is converted
/// by the caller (`convertOther`), as for any rich paste.
///
/// Cells keep bold, italic, strikethrough, code, safe links and line breaks;
/// other tags are dropped, their text kept. Nothing is loaded or run: the
/// HTML is only read as text.
public enum HTMLTables {
    /// Nil when the HTML has no table.
    public static func paragraphs(_ html: String, convertOther: (String) -> [PastedParagraph]) -> [PastedParagraph]? {
        let pattern = /(?i)<table\b[^>]*>[\s\S]*?<\/table\s*>/
        let matches = html.matches(of: pattern)
        guard !matches.isEmpty else { return nil }
        var result: [PastedParagraph] = []
        var cursor = html.startIndex
        for match in matches {
            result += convertOther(String(html[cursor..<match.range.lowerBound])).filter { !$0.content.isEmpty || $0.table != nil }
            if let table = table(from: String(html[match.range])) {
                result.append(PastedParagraph(type: .table, content: .empty, table: table))
            }
            cursor = match.range.upperBound
        }
        result += convertOther(String(html[cursor...])).filter { !$0.content.isEmpty || $0.table != nil }
        return result.isEmpty ? nil : result
    }

    /// One `<table>…</table>`. Nil when it has no cells.
    public static func table(from html: String) -> NoteTable? {
        var rows: [[RichText]] = []
        var alignments: [NoteTable.Alignment] = []
        var firstRowIsHeader = false
        let rowPattern = /(?i)<tr\b[^>]*>([\s\S]*?)(?:<\/tr\s*>|(?=<tr\b)|$)/
        let cellPattern = /(?i)<(td|th)\b([^>]*)>([\s\S]*?)(?:<\/(?:td|th)\s*>|(?=<t[dh]\b)|$)/
        let headerSection = html.firstMatch(of: /(?i)<thead\b[\s\S]*?<\/thead\s*>/).map { html.distance(from: html.startIndex, to: $0.range.upperBound) }
        for rowMatch in html.matches(of: rowPattern) {
            var cells: [RichText] = []
            var allHeaders = true
            for cellMatch in String(rowMatch.output.1).matches(of: cellPattern) {
                let isHeader = cellMatch.output.1.lowercased() == "th"
                allHeaders = allHeaders && isHeader
                let span = Int(cellMatch.output.2.firstMatch(of: /(?i)colspan\s*=\s*["']?(\d+)/)?.output.1 ?? "1") ?? 1
                cells.append(inline(String(cellMatch.output.3)))
                if rows.isEmpty { alignments.append(alignment(String(cellMatch.output.2))) }
                // A cell spanning columns: empty cells keep the grid rectangular.
                for _ in 1..<max(min(span, NoteTable.maxColumns), 1) {
                    cells.append(.empty)
                    if rows.isEmpty { alignments.append(.leading) }
                }
            }
            guard !cells.isEmpty else { continue }
            if rows.isEmpty {
                let inHead = headerSection.map { html.distance(from: html.startIndex, to: rowMatch.range.lowerBound) < $0 } ?? false
                firstRowIsHeader = allHeaders || inHead
            }
            rows.append(cells)
        }
        guard !rows.isEmpty else { return nil }
        return NoteTable(rows: rows, alignments: alignments, hasHeaderRow: firstRowIsHeader)
    }

    private static func alignment(_ attributes: String) -> NoteTable.Alignment {
        let value = attributes.firstMatch(of: /(?i)(?:align\s*=\s*["']?|text-align\s*:\s*)(left|center|right|start|end)/)?.output.1.lowercased()
        switch value {
        case "center": return .center
        case "right", "end": return .trailing
        default: return .leading
        }
    }

    /// A cell's HTML as rich text: inline tags to marks, `<br>` and block tags to line breaks.
    static func inline(_ html: String) -> RichText {
        var runs: [TextRun] = []
        var counts: [InlineMark: Int] = [:]
        var links: [URL?] = []
        var pendingBreak = false
        var text = ""
        func flush() {
            guard !text.isEmpty else { return }
            let marks = Set(counts.filter { $0.value > 0 }.map(\.key))
            runs.append(TextRun(text, marks: marks, link: links.last ?? nil))
            text = ""
        }
        func lineBreak() {
            pendingBreak = true
        }
        let tag = /<\s*(\/?)\s*([a-zA-Z][a-zA-Z0-9]*)([^>]*)>/
        let source = html.replacing(/(?i)<(script|style)\b[\s\S]*?<\/\1\s*>/, with: "").replacing(/<!--[\s\S]*?-->/, with: "")
        var cursor = source.startIndex
        func appendText(_ raw: Substring) {
            let collapsed = decodeEntities(String(raw).replacing(/\s+/, with: " "))
            guard !collapsed.isEmpty else { return }
            if pendingBreak {
                // No break before the cell's first words (only spaces so far, such as between pictures).
                if runs.isEmpty && text.allSatisfy({ $0 == " " }) {
                    text = ""
                } else {
                    text += "\n"
                }
                pendingBreak = false
                text += collapsed.drop { $0 == " " }
            } else {
                text += collapsed
            }
        }
        for match in source.matches(of: tag) {
            appendText(source[cursor..<match.range.lowerBound])
            cursor = match.range.upperBound
            let closing = !match.output.1.isEmpty
            let name = match.output.2.lowercased()
            let mark: InlineMark? = switch name {
            case "b", "strong": .bold
            case "i", "em": .italic
            case "s", "strike", "del": .strikethrough
            case "u": .underline
            case "code", "kbd", "samp": .code
            default: nil
            }
            if let mark {
                flush()
                counts[mark, default: 0] += closing ? -1 : 1
                if counts[mark, default: 0] < 0 { counts[mark] = 0 }
            } else if name == "a" {
                flush()
                if closing {
                    if !links.isEmpty { links.removeLast() }
                } else {
                    let href = match.output.3.firstMatch(of: /(?i)href\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/)
                    let raw = href.flatMap { $0.output.1 ?? $0.output.2 ?? $0.output.3 }.map { decodeEntities(String($0)) }
                    let url = raw.flatMap(URL.init(string:)).flatMap { LinkValidator.isAllowed($0) ? $0 : nil }
                    links.append(url)
                }
            } else if name == "br" || (["p", "div", "li"].contains(name) && closing) {
                lineBreak()
            }
        }
        appendText(source[cursor...])
        flush()
        var result = RichText(runs: runs)
        // Trim spaces at the very start and end of the cell.
        while let first = result.runs.first?.text.first, first == " " { result = result.split(atUTF16Offset: 1).tail }
        while let last = result.runs.last?.text.last, last == " " { result = result.split(atUTF16Offset: result.utf16Length - 1).head }
        return result
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "#39": "'"]
        var result = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semicolon = after.prefix(10).firstIndex(of: ";") {
                let name = String(after[..<semicolon])
                var decoded: String?
                if let value = named[name.lowercased()] {
                    decoded = value
                } else if name.hasPrefix("#x") || name.hasPrefix("#X"), let code = UInt32(name.dropFirst(2), radix: 16), let scalar = UnicodeScalar(code) {
                    decoded = String(Character(scalar))
                } else if name.hasPrefix("#"), let code = UInt32(name.dropFirst()), let scalar = UnicodeScalar(code) {
                    decoded = String(Character(scalar))
                }
                if let decoded {
                    result += decoded
                    rest = after[after.index(after: semicolon)...]
                    continue
                }
            }
            result += "&"
            rest = after
        }
        return result + rest
    }
}
