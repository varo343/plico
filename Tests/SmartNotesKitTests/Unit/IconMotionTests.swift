import AppKit
import Foundation
import SwiftUI
import Testing
@testable import SmartNotesKit

/// Every icon Plico shows has a motion of its own, and no two look alike.
@MainActor @Suite struct IconMotionTests {
    /// String literals in the sources that are SF Symbol names but not icons.
    private static let notIcons: Set<String> = [
        "a", "app", "k", "key", "left", "right", "mail", "grid", "number", "paragraph", "table", "line",
        "document", "scope", "ticket", "book", "message", "note",
    ]

    /// Every SF Symbol named in the app's sources.
    private static func symbolsInSources() throws -> Set<String> {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/SmartNotesKit")
        var symbols: Set<String> = []
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: /"([a-z0-9]+(?:\.[a-z0-9]+)*)"/) {
                let name = String(match.output.1)
                if !notIcons.contains(name), NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil {
                    symbols.insert(name)
                }
            }
        }
        return symbols
    }

    @Test func everyIconHasItsOwnMotion() throws {
        let symbols = try Self.symbolsInSources()
        #expect(symbols.count > 90)
        let missing = symbols.map(IconMotion.baseName).filter { IconMotion.catalogue[$0] == nil }.sorted()
        #expect(missing.isEmpty, "No motion for: \(missing)")
        // Filled variants are the same icon; inset.filled isn't a variant.
        #expect(IconMotion.baseName("checkmark.square.fill") == "checkmark.square")
        #expect(IconMotion.baseName("rectangle.lefthalf.inset.filled") == "rectangle.lefthalf.inset.filled")
    }

    /// What the eye tells apart: where it pivots, which ways it moves first,
    /// and how many beats it has.
    private struct Signature: Hashable {
        let anchor: UnitPoint
        let moves: [String]
        let beats: Int
    }

    private func signature(_ motion: IconMotion) -> Signature {
        let tracks: [(String, [IconKeyframe], Double)] = [
            ("angle", motion.angle, 0), ("x", motion.x, 0), ("y", motion.y, 0), ("scale", motion.scale, 1),
            ("scaleX", motion.scaleX, 1), ("scaleY", motion.scaleY, 1), ("opacity", motion.opacity, 1), ("shear", motion.shear, 0),
        ]
        let moves = tracks.compactMap { name, keys, rest -> String? in
            guard let first = keys.first(where: { $0.value != rest }) else { return nil }
            return name + (first.value > rest ? "+" : "-")
        }
        return Signature(anchor: motion.anchor, moves: moves, beats: tracks.map(\.1.count).max() ?? 0)
    }

    @Test func noTwoIconsMoveAlike() {
        var seen: [Signature: String] = [:]
        for (name, motion) in IconMotion.catalogue.sorted(by: { $0.key < $1.key }) {
            let key = signature(motion)
            #expect(seen[key] == nil, "\(name) moves like \(seen[key] ?? "")")
            seen[key] = name
        }
    }

    @Test func everyMotionIsShortAndEndsAtRest() {
        for (name, motion) in IconMotion.catalogue {
            let tracks: [([IconKeyframe], Double)] = [
                (motion.angle, 0), (motion.x, 0), (motion.y, 0), (motion.scale, 1),
                (motion.scaleX, 1), (motion.scaleY, 1), (motion.opacity, 1), (motion.shear, 0),
            ]
            #expect(tracks.contains { !$0.0.isEmpty }, "\(name) doesn't move")
            for (keys, rest) in tracks where !keys.isEmpty {
                #expect(keys.last?.value == rest, "\(name) doesn't end at rest")
                #expect(keys.map(\.duration).reduce(0, +) <= 0.6, "\(name) is too long")
            }
            #expect(motion.opacity.allSatisfy { $0.value >= 0.3 }, "\(name) disappears")
        }
    }

    /// The alpha of every pixel of `view`, drawn at 1×.
    private func alpha(_ view: some View) throws -> (values: [Double], width: Int) {
        let renderer = ImageRenderer(content: view.font(.system(size: 120)).foregroundStyle(.black))
        renderer.scale = 1
        let rep = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        var values: [Double] = []
        for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide { values.append(Double(rep.colorAt(x: x, y: y)?.alphaComponent ?? 0)) } }
        return (values, rep.pixelsWide)
    }

    private func parts(_ symbol: String, held: Double = 0, played: Double = 0) -> some View {
        Image(systemName: symbol).hidden().overlay {
            GlyphParts(kind: GlyphParts.Kind(symbol)!, symbol: symbol, held: held, played: played)
        }
    }

    /// Cut into parts, an icon still looks like its symbol at rest, and its
    /// parts really move in its pose.
    @Test func iconsInPartsLookLikeTheirSymbolAtRest() throws {
        let symbols = ["trash", "trash.fill", "plus.square.on.square", "doc.on.doc", "rectangle.righthalf.inset.filled",
                       "rectangle.lefthalf.inset.filled", "text.alignleft", "text.badge.plus", "ellipsis", "envelope",
                       "envelope.fill", "arrow.up.arrow.down", "checklist", "list.bullet", "list.number", "underline",
                       "strikethrough", "chevron.left.forwardslash.chevron.right"]
        for symbol in symbols {
            let kind = try #require(GlyphParts.Kind(symbol))
            let original = try alpha(Image(systemName: symbol))
            let rest = try alpha(parts(symbol))
            #expect(original.width == rest.width && original.values.count == rest.values.count, "\(symbol) changes size")
            let ink = original.values.filter { $0 > 0.5 }.count
            let differing = zip(original.values, rest.values).filter { abs($0 - $1) > 0.5 }.count
            // Duplicate's plain square is the front ring moved: a hair of antialiasing where it meets the other.
            let allowed = kind == .squares ? 0.015 : 0.002
            #expect(Double(differing) / Double(ink) <= allowed, "\(symbol) at rest differs: \(differing) of \(ink)")
            // Held poses at the end (a pair has traded places, the front one still on top); played ones under way.
            let poses = kind.holds ? [AnyView(parts(symbol, held: 1))] : [0.15, 0.3, 0.5].map { AnyView(parts(symbol, played: $0)) }
            let moved = try poses.map { pose in zip(original.values, try alpha(pose).values).filter { abs($0 - $1) > 0.5 }.count }.max() ?? 0
            // Underline and strikethrough only draw their bar, a small part of them.
            let least: Double = if case .rule = kind { 0.03 } else { 0.1 }
            #expect(Double(moved) / Double(ink) > least, "\(symbol) hardly moves: \(moved) of \(ink)")
        }
        // The nested text lines: none drawn as it starts, all of them at the end.
        #expect(GlyphParts.lineReveal(0, played: 0.001) < 0.05 && GlyphParts.lineReveal(3, played: 0.999) > 0.95)
        #expect(GlyphParts.lineReveal(3, played: 0) == 1 && GlyphParts.lineReveal(3, played: 1) == 1)
        #expect(GlyphParts.barReveal(played: 0.1) == 0 && GlyphParts.barReveal(played: 0) == 1)
    }

    /// Whether some pixel of `image` within a pixel of (x, y) is near `value`.
    private static func matchesNearby(_ value: Double, in image: [[Double]], x: Int, y: Int) -> Bool {
        for ny in max(y - 1, 0)...min(y + 1, image.count - 1) {
            for nx in max(x - 1, 0)...min(x + 1, image[ny].count - 1) where abs(image[ny][nx] - value) <= 0.5 { return true }
        }
        return false
    }

    /// On screen too, not only in `ImageRenderer`: a window draws masks its
    /// own way, and once lost the underline's bar where the renderer kept it.
    @Test func iconsInPartsLookLikeTheirSymbolOnScreen() throws {
        _ = NSApplication.shared
        let symbols = ["trash", "plus.square.on.square", "doc.on.doc", "rectangle.righthalf.inset.filled", "text.alignleft",
                       "text.badge.plus", "ellipsis", "envelope", "envelope.fill", "arrow.up.arrow.down", "checklist",
                       "list.bullet", "list.number", "underline", "strikethrough", "chevron.left.forwardslash.chevron.right"]
        func onScreen(_ view: some View) throws -> [[Double]] {
            let host = NSHostingView(rootView: view.font(.system(size: 40, weight: .semibold)).foregroundStyle(.black)
                .frame(width: 70, height: 70).background(.white))
            host.frame = NSRect(x: 0, y: 0, width: 70, height: 70)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            var values: [[Double]] = []
            for y in 0..<rep.pixelsHigh { values.append((0..<rep.pixelsWide).map { Double(rep.colorAt(x: $0, y: y)?.brightnessComponent ?? 1) }) }
            return values
        }
        for symbol in symbols {
            let original = try onScreen(Image(systemName: symbol))
            let parts = try onScreen(MotionIcon(symbol: symbol, size: nil))
            let ink = original.joined().filter { $0 < 0.5 }.count
            // A pixel differs when nothing within a pixel of it matches: the two may sit half a pixel apart.
            var differing = 0
            for y in original.indices {
                for x in original[y].indices where !Self.matchesNearby(original[y][x], in: parts, x: x, y: y) { differing += 1 }
            }
            // Duplicate: the same hair of antialiasing where its squares meet.
            let allowed = symbol == "plus.square.on.square" ? 0.04 : 0.02
            #expect(Double(differing) / Double(ink) <= allowed, "\(symbol) on screen differs: \(differing) of \(ink)")
        }
    }
}
