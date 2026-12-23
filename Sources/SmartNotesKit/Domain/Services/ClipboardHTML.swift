import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Copied blocks as HTML for rich editors (Teams, Outlook, Mail, web pages):
/// tables stay tables, formatting stays formatting, and pictures travel
/// inside the HTML as `data:` images, so nothing points back at Plico.
public enum ClipboardHTML {
    /// Teams refuses a paste over about 250,000 characters ("Paste limit
    /// exceeded"), and embedded pictures count: the copy stays below this.
    public static let characterBudget = 150_000

    /// Pixels per point and JPEG quality, sharpest first: the first one whose
    /// HTML fits the budget is used.
    struct Quality {
        let scale: Double
        let jpeg: Double
    }
    static let qualities = [
        Quality(scale: 2, jpeg: 0.8), Quality(scale: 1.5, jpeg: 0.7),
        Quality(scale: 1, jpeg: 0.65), Quality(scale: 1, jpeg: 0.45),
    ]

    public static func html(of paragraphs: [PastedParagraph], budget: Int = characterBudget) -> String {
        render(paragraphs, budget: budget).html
    }

    /// The HTML, and how many pictures had to be left out (named
    /// "[Image]") because even the smallest pictures didn't all fit.
    static func render(_ paragraphs: [PastedParagraph], budget: Int) -> (html: String, omitted: Int) {
        for quality in qualities {
            let renderer = Renderer(quality: quality)
            let html = renderer.html(paragraphs)
            if html.utf16.count <= budget { return (html, 0) }
        }
        // Still too long: pictures in order while they fit, the rest named.
        let last = qualities[qualities.count - 1]
        let textOnly = Renderer(quality: last, allowance: 0).html(paragraphs)
        let renderer = Renderer(quality: last, allowance: max(budget - textOnly.utf16.count, 0))
        return (renderer.html(paragraphs), renderer.omitted)
    }

    /// The grid alone, at the sharpest quality (tests, previews).
    public static func table(_ table: NoteTable) -> String {
        Renderer(quality: qualities[0]).table(table)
    }

    final class Renderer {
        let quality: Quality
        /// Characters left for pictures; nil when there is no limit.
        var allowance: Int?
        private(set) var omitted = 0

        init(quality: Quality, allowance: Int? = nil) {
            self.quality = quality
            self.allowance = allowance
        }

        func html(_ paragraphs: [PastedParagraph]) -> String {
            var html = "<meta charset=\"utf-8\">"
            var openLists: [(tag: String, level: Int)] = []

            func closeLists(downTo level: Int) {
                while let last = openLists.last, last.level >= level {
                    html += "</li></\(last.tag)>"
                    openLists.removeLast()
                }
            }

            for paragraph in paragraphs {
                let text = inline(paragraph.content) + (paragraph.tag.map { " " + escape(hashtag($0)) } ?? "")
                if paragraph.type.isListLike {
                    let tag = paragraph.type == .numberedItem ? "ol" : "ul"
                    let level = max(paragraph.indentLevel, 0)
                    // Deeper items open a list inside the open item; shallower ones close back to their level.
                    closeLists(downTo: level + 1)
                    if let last = openLists.last, last.level == level, last.tag == tag {
                        html += "</li>"
                    } else {
                        closeLists(downTo: level)
                        html += "<\(tag)>"
                        openLists.append((tag, level))
                    }
                    let box = paragraph.type == .checklistItem ? (paragraph.isChecked ? "☑ " : "☐ ") : ""
                    html += "<li>" + box + text
                    if let image = paragraph.image { html += "<br>" + img(image, width: 320) }
                    if let detail = paragraph.detail, !detail.isEmpty { html += "<blockquote>\(inline(detail))</blockquote>" }
                    continue
                }
                closeLists(downTo: 0)
                switch paragraph.type {
                case .paragraph: html += "<p>\(text)</p>"
                case .heading1: html += "<h2>\(text)</h2>"
                case .heading2: html += "<h3>\(text)</h3>"
                case .heading3: html += "<h4>\(text)</h4>"
                case .quote: html += "<blockquote>\(text)</blockquote>"
                case .image:
                    if let image = paragraph.image { html += "<p>" + img(image, width: paragraph.imageWidth ?? 480) + "</p>" }
                    if !paragraph.content.isEmpty { html += "<p><i>\(text)</i></p>" }
                case .table:
                    if let table = paragraph.table { html += self.table(table) }
                    if !paragraph.content.isEmpty { html += "<p><i>\(text)</i></p>" }
                case .bulletItem, .numberedItem, .checklistItem: break
                }
                if paragraph.type != .image, let image = paragraph.image { html += "<p>" + img(image, width: 320) + "</p>" }
                if let detail = paragraph.detail, !detail.isEmpty { html += "<blockquote>\(inline(detail))</blockquote>" }
            }
            closeLists(downTo: 0)
            return html
        }

        /// The grid with a header row (when the table has one), each column's
        /// alignment, and every cell's pictures side by side above its text, at
        /// the size Plico shows them.
        func table(_ table: NoteTable) -> String {
            let border = "border:1px solid #c8c8c8;padding:6px 10px;vertical-align:top"
            var html = "<table border=\"1\" cellpadding=\"6\" cellspacing=\"0\" style=\"border-collapse:collapse;font-family:-apple-system,'Segoe UI',sans-serif;font-size:14px\">"
            for row in 0..<table.rowCount {
                let isHeader = table.hasHeaderRow && row == 0
                if row == 0, isHeader { html += "<thead>" }
                if row == (table.hasHeaderRow ? 1 : 0) { html += "<tbody>" }
                html += "<tr>"
                for column in 0..<table.columnCount {
                    let tag = isHeader ? "th" : "td"
                    let align = table.alignments[column].htmlValue
                    html += "<\(tag) align=\"\(align)\" style=\"\(border);text-align:\(align)\">"
                    let pictures = table.images(row: row, column: column)
                    let width: Double = pictures.count > 1 ? 160 : 240
                    html += pictures.map { img($0, width: width) }.joined(separator: " ")
                    let text = inline(table.rows[row][column])
                    if !pictures.isEmpty, !text.isEmpty { html += "<br>" }
                    html += text.isEmpty && pictures.isEmpty ? "<br>" : text
                    html += "</\(tag)>"
                }
                html += "</tr>"
                if isHeader { html += "</thead>" }
            }
            if table.rowCount > (table.hasHeaderRow ? 1 : 0) { html += "</tbody>" }
            return html + "</table>"
        }

        /// A picture shown `width` points wide (never wider than its pixels),
        /// embedded; "[Image]" when it doesn't fit what is left of the budget.
        func img(_ image: NoteImage, width: Double) -> String {
            let placeholder = "<i>[Image]</i>"
            guard let size = ClipboardHTML.uprightSize(of: image) else { return "" }
            let shown = min(width, size.width).rounded()
            let height = (size.height * shown / size.width).rounded()
            if allowance == 0 {
                omitted += 1
                return placeholder
            }
            guard let data = ClipboardHTML.jpeg(image, width: Int(shown * quality.scale), quality: quality.jpeg) else { return "" }
            let tag = "<img src=\"data:image/jpeg;base64,\(data.base64EncodedString())\" width=\"\(Int(shown))\" height=\"\(Int(height))\" alt=\"Image\" style=\"width:\(Int(shown))px;height:\(Int(height))px;vertical-align:top\">"
            if let left = allowance {
                guard tag.utf16.count <= left else {
                    omitted += 1
                    return placeholder
                }
                allowance = left - tag.utf16.count
            }
            return tag
        }
    }

    // MARK: Pictures

    /// Width and height as shown, after any EXIF rotation.
    static func uprightSize(of image: NoteImage) -> CGSize? {
        guard let size = NoteImage.pixelSize(of: image.data) else { return nil }
        let orientation = CGImageSourceCreateWithData(image.data as CFData, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
            .flatMap { $0[kCGImagePropertyOrientation] as? Int } ?? 1
        return orientation >= 5 ? CGSize(width: size.height, height: size.width) : size
    }

    /// A JPEG `width` pixels wide (never enlarged), upright, transparency on
    /// white: small, and readable by every chat client.
    static func jpeg(_ image: NoteImage, width: Int, quality: Double) -> Data? {
        guard let size = uprightSize(of: image), width > 0,
              let source = CGImageSourceCreateWithData(image.data as CFData, nil) else { return nil }
        let longSide = max(size.width, size.height)
        let target = min(longSide, (Double(width) * longSide / size.width).rounded(.up))
        guard let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: Int(target),
              ] as CFDictionary),
              let context = CGContext(
                  data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.draw(picture, in: bounds)
        guard let flat = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, flat, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    // MARK: Text

    static func inline(_ text: RichText) -> String {
        text.runs.map { run in
            var value = escape(run.text).replacingOccurrences(of: "\n", with: "<br>")
            if run.marks.contains(.code) { value = "<code>" + value + "</code>" }
            if run.marks.contains(.bold) { value = "<b>" + value + "</b>" }
            if run.marks.contains(.italic) { value = "<i>" + value + "</i>" }
            if run.marks.contains(.underline) { value = "<u>" + value + "</u>" }
            if run.marks.contains(.strikethrough) { value = "<s>" + value + "</s>" }
            if let link = run.link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                value = "<a href=\"" + escape(link.absoluteString) + "\">" + value + "</a>"
            }
            return value
        }.joined()
    }

    static func escape(_ text: String) -> String {
        var result = ""
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            default: result.append(character)
            }
        }
        return result
    }

    private static func hashtag(_ tag: BlockTag) -> String {
        "#" + tag.label.lowercased().components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: "-")
    }
}

extension NoteTable.Alignment {
    var htmlValue: String {
        switch self {
        case .leading: "left"
        case .center: "center"
        case .trailing: "right"
        }
    }
}
