import SwiftUI

/// An icon whose parts move on their own: the trash lid opens, the two
/// squares of Duplicate trade places, the filled half of a column icon
/// crosses over, the lines of nested text draw themselves, the envelope's
/// flap opens, the code slash blinks like a caret. Every part is cut
/// from the SF Symbol itself, so at rest it looks exactly like the symbol
/// (`IconMotionTests` compares them pixel by pixel). Symbols without
/// parts move as a whole (`IconMotion`).
///
/// `active` is the hover (or menu highlight): icons that hold a pose (a lid,
/// a swap) keep it while it's true; the others play when it turns true.
/// `trigger` plays the motion again whenever it changes (a selection, an
/// appearance). Reduce Motion keeps every icon still.
struct SymbolGlyph<Trigger: Equatable & Sendable>: View {
    let symbol: String
    var active = false
    var trigger: Trigger

    @State private var activations = 0
    @State private var blinkStart = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                Image(systemName: symbol)
            } else if let parts = GlyphParts.Kind(symbol) {
                partsView(parts)
            } else {
                Image(systemName: symbol)
                    .iconMotion(for: symbol, on: GlyphTrigger(activations: activations, trigger: trigger))
            }
        }
        .onChange(of: active) { _, isActive in
            if isActive { activations += 1; blinkStart = .now }
        }
    }

    @ViewBuilder private func partsView(_ kind: GlyphParts.Kind) -> some View {
        if kind == .caret && active {
            // Blinks for as long as it is hovered, like a caret waiting for text: off first.
            Image(systemName: symbol).hidden().overlay {
                TimelineView(.periodic(from: blinkStart, by: Self.blink)) { context in
                    let off = Int(max(context.date.timeIntervalSince(blinkStart), 0) / Self.blink) % 2 == 0
                    GlyphParts(kind: kind, symbol: symbol, held: off ? 1 : 0, played: 0)
                        .animation(.easeInOut(duration: 0.1), value: off)
                }
            }
        } else if kind.holds {
            // Held while active; a trigger plays it there and back.
            Image(systemName: symbol).hidden().overlay {
                GlyphParts(kind: kind, symbol: symbol, held: active ? 1 : 0, played: 0)
                    .animation(.spring(duration: 0.32, bounce: 0.3), value: active)
                    .keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, played in
                        view.environment(\.glyphPlayed, played)
                    } keyframes: { _ in
                        KeyframeTrack { CubicKeyframe(1, duration: 0.18); CubicKeyframe(1, duration: 0.12); CubicKeyframe(0, duration: 0.2) }
                    }
            }
        } else {
            Image(systemName: symbol).hidden().overlay {
                Color.clear.keyframeAnimator(
                    initialValue: 0.0, trigger: GlyphTrigger(activations: activations, trigger: trigger)
                ) { _, played in
                    GlyphParts(kind: kind, symbol: symbol, held: 0, played: played)
                } keyframes: { _ in
                    // A slide goes there and back; lines draw from nothing (0 → 1) and are then at rest again.
                    KeyframeTrack {
                        for (value, duration) in kind.thereAndBack ? [(1.0, 0.2), (1, 0.1), (0, 0.22)] : [(0.001, 0.001), (1, kind.playDuration)] {
                            CubicKeyframe(value, duration: duration)
                        }
                    }
                }
            }
        }
    }
}

extension SymbolGlyph {
    /// Half a caret blink.
    static var blink: TimeInterval { 0.45 }
}

extension SymbolGlyph where Trigger == Int {
    init(symbol: String, active: Bool = false) {
        self.init(symbol: symbol, active: active, trigger: 0)
    }
}

private struct GlyphTrigger<T: Equatable & Sendable>: Equatable, Sendable {
    var activations: Int
    var trigger: T
}

private struct GlyphPlayedKey: EnvironmentKey {
    static let defaultValue = 0.0
}

extension EnvironmentValues {
    fileprivate var glyphPlayed: Double {
        get { self[GlyphPlayedKey.self] }
        set { self[GlyphPlayedKey.self] = newValue }
    }
}

/// The parts of one symbol at `progress` 0 (at rest) to 1 (the pose).
/// Positions are fractions of the symbol's own frame, measured from the
/// symbols as drawn (`IconMotionTests` renders them to check).
struct GlyphParts: View, @preconcurrency Animatable {
    enum Kind: Equatable {
        case lid, squares, docs, slide(towardLeading: Bool), lines, badgeLines
        case dots, flap(filled: Bool), arrows, list(GlyphList), rule(ClosedRange<Double>), caret

        init?(_ symbol: String) {
            let filled = symbol.split(separator: ".").contains("fill")
            switch IconMotion.baseName(symbol) {
            case "trash": self = .lid
            case "plus.square.on.square": self = .squares
            case "doc.on.doc": self = .docs
            case "rectangle.righthalf.inset.filled": self = .slide(towardLeading: true)
            case "rectangle.lefthalf.inset.filled": self = .slide(towardLeading: false)
            case "text.alignleft": self = .lines
            case "text.badge.plus": self = .badgeLines
            case "ellipsis": self = .dots
            case "envelope": self = .flap(filled: filled)
            case "arrow.up.arrow.down": self = .arrows
            case "list.bullet": self = .list(.bullets)
            case "list.number": self = .list(.numbers)
            case "checklist": self = .list(.checks)
            case "underline": self = .rule(Self.underlineBar)
            case "strikethrough": self = .rule(Self.strikeBar)
            case "chevron.left.forwardslash.chevron.right": self = .caret
            default: return nil
            }
        }

        /// Kept in their pose while hovered, rather than played once.
        var holds: Bool {
            switch self {
            case .lid, .squares, .docs, .flap, .caret: true
            default: false
            }
        }

        /// Played there and back (a step out and home), rather than drawn in.
        var thereAndBack: Bool {
            switch self {
            case .slide, .arrows: true
            default: false
            }
        }

        /// The bars under `underline` and through `strikethrough`, top to bottom.
        static let underlineBar = 0.80...0.95
        static let strikeBar = 0.445...0.55

        /// How long a played motion takes: a bar is drawn slowly enough to watch.
        var playDuration: Double {
            if case .rule = self { 0.75 } else { 0.55 }
        }
    }

    let kind: Kind
    let symbol: String
    var held: Double
    var played: Double
    @Environment(\.glyphPlayed) private var playedFromEnvironment

    var animatableData: Double {
        get { held }
        set { held = newValue }
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let progress = min(max(max(held, played, playedFromEnvironment), 0), 1)
            switch kind {
            case .lid: lid(size, progress)
            case .squares: squares(size, progress)
            case .docs: docs(size, progress)
            case .slide(let towardLeading): slide(size, progress, towardLeading: towardLeading)
            case .lines: lines(size, played, bands: Self.lineBands, startX: 0.1012)
            case .badgeLines: badgeLines(size, played)
            case .dots: dots(size, played)
            case .flap(let filled): flap(size, progress, filled: filled)
            case .arrows: arrows(size, progress)
            case .list(let list): self.list(size, played, list)
            case .rule(let bar): rule(size, played, bar: bar)
            case .caret: caret(size, progress)
            }
        }
    }

    private var glyph: some View { Image(systemName: symbol).drawingGroup() }

    // MARK: Trash: the lid swings open on its right end

    /// The lid (handle and bar) ends here; the can starts below.
    static let lidBottom = 0.279

    private func lid(_ size: CGSize, _ progress: Double) -> some View {
        let split = size.height * Self.lidBottom
        return ZStack {
            glyph.mask(alignment: .top) { Rectangle().padding(.top, split) }
            glyph.mask(alignment: .top) { Rectangle().frame(height: split) }
                .rotationEffect(.degrees(24 * progress), anchor: UnitPoint(x: 0.93, y: Self.lidBottom))
                .offset(y: -size.height * 0.05 * progress)
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: Duplicate: the two squares trade places

    /// The front square (with the plus) and the one behind, as frames in the symbol.
    static let frontSquare = CGRect(x: 0.2802, y: 0.2594, width: 0.6225, height: 0.6653)
    static let backSquare = CGRect(x: 0.0973, y: 0.0711, width: 0.6225, height: 0.6653)
    /// The space the symbol leaves around the front square, in strokes: none,
    /// the square behind runs right up to it.
    static let squareGap = 0.0

    private func squares(_ size: CGSize, _ progress: Double) -> some View {
        let front = Self.frontSquare.scaled(size), back = Self.backSquare.scaled(size)
        let move = CGSize(width: back.midX - front.midX, height: back.midY - front.midY)
        // A straight slide along the diagonal: each takes the other's place.
        // The front square, plus and all, stays on top the whole way; the
        // other passes underneath it.
        let firstOffset = CGSize(width: move.width * progress, height: move.height * progress)
        let secondOffset = CGSize(width: move.width * (1 - progress), height: move.height * (1 - progress))
        let stroke = size.height * 0.067
        let inner = front.insetBy(dx: stroke * 1.1, dy: stroke * 1.1)
        // The front square, cut out of the symbol; the square behind is its
        // ring without the plus.
        let ring = glyph.mask(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Rectangle().frame(width: front.width, height: front.height).offset(x: front.minX, y: front.minY)
                RoundedRectangle(cornerRadius: front.width * 0.16)
                    .frame(width: inner.width, height: inner.height).offset(x: inner.minX, y: inner.minY)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
        }
        let square = glyph.mask(alignment: .topLeading) {
            Rectangle().frame(width: front.width, height: front.height).offset(x: front.minX, y: front.minY)
        }
        let frontFrame = front.offsetBy(dx: firstOffset.width, dy: firstOffset.height)
        return ZStack(alignment: .topLeading) {
            ring.offset(secondOffset).mask(alignment: .topLeading) { cutout(size, frontFrame, gap: stroke * Self.squareGap) }
            square.offset(firstOffset)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// Everything but `frame` grown by `gap`: what shows of a shape behind it.
    private func cutout(_ size: CGSize, _ frame: CGRect, gap: Double) -> some View {
        let hole = frame.insetBy(dx: -gap, dy: -gap)
        return ZStack(alignment: .topLeading) {
            Rectangle().frame(width: size.width, height: size.height)
            RoundedRectangle(cornerRadius: hole.width * 0.28)
                .frame(width: hole.width, height: hole.height)
                .offset(x: hole.minX, y: hole.minY)
                .blendMode(.destinationOut)
        }
        .compositingGroup()
    }

    // MARK: Copy: the two pages trade places

    static let frontDoc = CGRect(x: 0.1, y: 0.2357, width: 0.608, height: 0.7036)
    static let backDoc = CGRect(x: 0.292, y: 0.0607, width: 0.608, height: 0.7036)
    /// The symbol draws the page behind right up to the front page's edge.
    static let docGap = 0.008

    private func docs(_ size: CGSize, _ progress: Double) -> some View {
        let front = Self.frontDoc.scaled(size), back = Self.backDoc.scaled(size)
        let move = CGSize(width: back.midX - front.midX, height: back.midY - front.midY)
        // A straight slide: the front page to the back corner, the back page
        // to the front.
        let frontPageOffset = CGSize(width: move.width * progress, height: move.height * progress)
        let backPageOffset = CGSize(width: -move.width * progress, height: -move.height * progress)
        let grow = size.width * 0.02
        // The front page, cut out of the symbol as it is. Its outline grows
        // only a hair at the top and right, where the page behind touches it,
        // so no stub of that page travels along.
        let frontShape = Self.pageShape(front, grow: grow).mask(alignment: .topLeading) {
            let hair = size.width * 0.001
            let box = CGRect(x: front.minX - grow, y: front.minY - hair,
                             width: front.width + grow + hair, height: front.height + grow + hair)
            Rectangle().frame(width: box.width, height: box.height).offset(x: box.minX, y: box.minY)
        }
        let frontPage = glyph.mask(alignment: .topLeading) { frontShape }
        // The page behind has a narrower fold: what shows of it comes from the
        // symbol, the part hidden behind (left and bottom edges, the same on
        // both pages) from the front page.
        let backVisible = glyph.mask(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                let area = back.insetBy(dx: -grow, dy: -grow)
                Rectangle().frame(width: area.width, height: area.height).offset(x: area.minX, y: area.minY)
                Self.pageShape(front, grow: grow).blendMode(.destinationOut)
            }
            .compositingGroup()
        }
        // The left edge and the bottom edge, clear of the fold.
        let leftEdge = CGRect(x: front.minX - grow, y: front.minY + front.height * 0.15, width: front.width * 0.3, height: front.height * 0.85 + grow)
        let bottomEdge = CGRect(x: front.minX - grow, y: front.minY + front.height * 0.7, width: front.width * 0.75, height: front.height * 0.3 + grow)
        let backHidden = glyph.mask(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Rectangle().frame(width: leftEdge.width, height: leftEdge.height).offset(x: leftEdge.minX, y: leftEdge.minY)
                Rectangle().frame(width: bottomEdge.width, height: bottomEdge.height).offset(x: bottomEdge.minX, y: bottomEdge.minY)
            }
        }
        .offset(move)
        // Where the page behind meets the front page's top and right: at rest
        // it joins them, and it fades as soon as they move.
        let joints = glyph.mask(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Self.pageShape(front, grow: grow)
                frontShape.blendMode(.destinationOut)
            }
            .compositingGroup()
        }
        .opacity(max(0, 1 - progress * 8))
        let backPage = ZStack(alignment: .topLeading) { backVisible; backHidden; joints }
        let shapeInFront = front.offsetBy(dx: frontPageOffset.width, dy: frontPageOffset.height)
        let behindMask = ZStack(alignment: .topLeading) {
            Rectangle().frame(width: size.width, height: size.height)
            Self.pageShape(shapeInFront, grow: size.width * Self.docGap).blendMode(.destinationOut)
        }
        .compositingGroup()
        // The front page stays on top the whole way; the other passes underneath.
        return ZStack(alignment: .topLeading) {
            backPage.offset(backPageOffset).mask(alignment: .topLeading) { behindMask }
            frontPage.offset(frontPageOffset)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// A page with its corner folded, grown by `grow` all round.
    private static func pageShape(_ box: CGRect, grow: Double) -> some View {
        let fold = CGPoint(x: box.minX + box.width * 0.53, y: box.minY + box.height * 0.36)
        let path = Path { path in
            path.move(to: CGPoint(x: box.minX, y: box.minY))
            path.addLine(to: CGPoint(x: fold.x, y: box.minY))
            path.addLine(to: CGPoint(x: box.maxX, y: fold.y))
            path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
            path.addLine(to: CGPoint(x: box.minX, y: box.maxY))
            path.closeSubpath()
        }
        return ZStack {
            path.fill()
            path.stroke(style: StrokeStyle(lineWidth: grow * 2, lineJoin: .round))
        }
    }

    // MARK: Columns: the filled half crosses over and back

    /// The filled half of `rectangle.righthalf.inset.filled`, and how far the other half is.
    static let filledHalf = CGRect(x: 0.4982, y: 0.215, width: 0.3061, height: 0.57)
    static let halfTravel = 0.306

    private func slide(_ size: CGSize, _ progress: Double, towardLeading: Bool) -> some View {
        var filled = Self.filledHalf
        if !towardLeading { filled.origin.x -= Self.halfTravel }
        let area = filled.insetBy(dx: -0.03, dy: -0.04).scaled(size)
        let distance = size.width * Self.halfTravel * (towardLeading ? -1 : 1) * progress
        return ZStack(alignment: .topLeading) {
            glyph.mask(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    Rectangle().frame(width: size.width, height: size.height)
                    Rectangle().frame(width: area.width, height: area.height).offset(x: area.minX, y: area.minY).blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            glyph.mask(alignment: .topLeading) {
                Rectangle().frame(width: area.width, height: area.height).offset(x: area.minX, y: area.minY)
            }
            .offset(x: distance)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    // MARK: Nested text: the lines draw themselves

    /// The rows of `text.alignleft`, top to bottom.
    static let lineBands: [ClosedRange<Double>] = [0.0837...0.1626, 0.335...0.4138, 0.5862...0.665, 0.8374...0.9163]

    /// How much of line `index` shows at `played` (0 and 1 are at rest: all of it).
    static func lineReveal(_ index: Int, played: Double) -> Double {
        guard played > 0, played < 1 else { return 1 }
        return 1 - pow(1 - stagger(index, played: played, span: 0.5), 3)
    }

    private func lines(_ size: CGSize, _ played: Double, bands: [ClosedRange<Double>], startX: Double, firstIndex: Int = 0,
                       pad: Double = 0.04) -> some View {
        glyph.mask(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(bands.enumerated()), id: \.offset) { index, band in
                    let top = size.height * (band.lowerBound - pad), height = size.height * (band.upperBound - band.lowerBound + 2 * pad)
                    let start = size.width * (startX - 0.02)
                    Rectangle()
                        .frame(width: max((size.width - start) * Self.lineReveal(firstIndex + index, played: played), 0), height: height)
                        .offset(x: start, y: top)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .frame(width: size.width, height: size.height)
    }

    /// `text.badge.plus`: the plus badge spins in, the lines draw after it.
    static let badge = CGRect(x: 0.1012, y: 0.0776, width: 0.4008, height: 0.4521)

    private func badgeLines(_ size: CGSize, _ played: Double) -> some View {
        let badge = Self.badge.insetBy(dx: -0.02, dy: -0.02).scaled(size)
        let turn = played > 0 && played < 1 ? min(played / 0.45, 1) : 0
        return ZStack(alignment: .topLeading) {
            glyph.mask(alignment: .topLeading) {
                Rectangle().frame(width: badge.width, height: badge.height).offset(x: badge.minX, y: badge.minY)
            }
            .rotationEffect(.degrees(90 * (1 - pow(1 - turn, 3))), anchor: UnitPoint(x: Self.badge.midX, y: Self.badge.midY))
            .scaleEffect(1 + 0.25 * sin(.pi * turn), anchor: UnitPoint(x: Self.badge.midX, y: Self.badge.midY))
            lines(size, played, bands: [0.1507...0.2192, 0.3836...0.4521], startX: 0.5668, firstIndex: 1)
            lines(size, played, bands: [0.6164...0.6849, 0.8493...0.9224], startX: 0.1012, firstIndex: 3)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
    // MARK: Shared pieces

    /// The symbol inside `rect` (fractions), or outside it with `inverted`.
    private func cut(_ size: CGSize, _ rect: CGRect, inverted: Bool = false) -> some View {
        let box = rect.scaled(size)
        return glyph.mask(alignment: .topLeading) {
            // A path in the frame's own coordinates: an offset shape in a mask
            // can be dropped on screen (it was, for the underline's bar).
            Path { path in
                if inverted { path.addRect(CGRect(origin: .zero, size: size)) }
                path.addRect(box)
            }
            .fill(style: FillStyle(eoFill: true))
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// The symbol inside the polygon `points` (fractions), or outside it.
    private func cut(_ size: CGSize, polygon points: [CGPoint], inverted: Bool = false) -> some View {
        let path = Path { path in
            path.addLines(points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) })
            path.closeSubpath()
        }
        return glyph.mask(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if inverted { Rectangle().frame(width: size.width, height: size.height) }
                path.fill().blendMode(inverted ? .destinationOut : .normal)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .compositingGroup()
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// How far part `index` has come in at `played`, 0 to 1 (at rest, 0 and 1: all the way).
    static func stagger(_ index: Int, played: Double, step: Double = 0.13, span: Double) -> Double {
        guard played > 0, played < 1 else { return 1 }
        return min(max((played - Double(index) * step) / span, 0), 1)
    }

    /// A pop: from nothing past full size and back (an ease with overshoot).
    static func pop(_ t: Double) -> Double {
        let u = t - 1
        return 1 + 2.4 * u * u * u + 1.4 * u * u
    }

    // MARK: Ellipsis: the dots come one by one

    /// The three dots, left to right, and the height of their middle.
    static let dotColumns: [ClosedRange<Double>] = [0.0...0.3318, 0.3318...0.6659, 0.6659...1.0]
    static let dotCentres = [0.1636, 0.5, 0.8318]

    private func dots(_ size: CGSize, _ played: Double) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<3, id: \.self) { index in
                let column = Self.dotColumns[index]
                let t = Self.stagger(index, played: played, step: 0.16, span: 0.36)
                cut(size, CGRect(x: column.lowerBound, y: 0, width: column.upperBound - column.lowerBound, height: 1))
                    .scaleEffect(max(Self.pop(t), 0.001), anchor: UnitPoint(x: Self.dotCentres[index], y: 0.493))
                    .opacity(min(t * 4, 1))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    // MARK: Mail: the flap opens

    /// The flap of `envelope` (the V inside, below the top edge, which stays)
    /// and of `envelope.fill` (the top triangle, top edge and all), and the
    /// line each swings up on.
    static let flapOutline = [CGPoint(x: 0.17, y: 0.155), CGPoint(x: 0.83, y: 0.155), CGPoint(x: 0.83, y: 0.45),
                              CGPoint(x: 0.62, y: 0.555), CGPoint(x: 0.5, y: 0.645), CGPoint(x: 0.38, y: 0.555),
                              CGPoint(x: 0.17, y: 0.45)]
    static let flapFilled = [CGPoint(x: 0.05, y: 0.0), CGPoint(x: 0.95, y: 0.0), CGPoint(x: 0.95, y: 0.12),
                             CGPoint(x: 0.5, y: 0.585), CGPoint(x: 0.05, y: 0.12)]

    private func flap(_ size: CGSize, _ progress: Double, filled: Bool) -> some View {
        let points = filled ? Self.flapFilled : Self.flapOutline
        let hinge = filled ? 0.0837 : 0.155
        return ZStack(alignment: .topLeading) {
            cut(size, polygon: points, inverted: true)
            // Folds up over the top edge: flat halfway, then pointing up.
            cut(size, polygon: points)
                .scaleEffect(x: 1, y: 1 - 1.7 * progress, anchor: UnitPoint(x: 0.5, y: hinge))
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    // MARK: Sort: the arrows step apart

    /// The up arrow (left), whose head reaches over the middle at the top; the rest is the down arrow.
    static let upArrow = [CGPoint(x: 0, y: 0), CGPoint(x: 0.53, y: 0), CGPoint(x: 0.53, y: 0.55),
                          CGPoint(x: 0.45, y: 0.55), CGPoint(x: 0.45, y: 1), CGPoint(x: 0, y: 1)]

    private func arrows(_ size: CGSize, _ progress: Double) -> some View {
        let step = size.height * 0.1 * progress
        return ZStack(alignment: .topLeading) {
            cut(size, polygon: Self.upArrow).offset(y: -step)
            cut(size, polygon: Self.upArrow, inverted: true).offset(y: step)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    // MARK: Lists: each row's mark, then its line

    private func list(_ size: CGSize, _ played: Double, _ list: GlyphList) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(list.rows.enumerated()), id: \.offset) { index, row in
                let t = Self.stagger(index, played: played, span: 0.3)
                let mark = cut(size, CGRect(x: 0, y: row.lowerBound, width: list.marks, height: row.upperBound - row.lowerBound))
                let centre = UnitPoint(x: list.marks / 2 + 0.04, y: (row.lowerBound + row.upperBound) / 2)
                switch list {
                case .bullets:
                    mark.scaleEffect(max(Self.pop(t), 0.001), anchor: centre).opacity(min(t * 4, 1))
                case .numbers:
                    mark.offset(y: size.height * 0.12 * (1 - t)).opacity(t)
                        .mask(alignment: .topLeading) {
                            Rectangle().frame(width: size.width, height: size.height * (row.upperBound - row.lowerBound))
                                .offset(y: size.height * row.lowerBound)
                        }
                case .checks:
                    mark.rotationEffect(.degrees(-50 * (1 - t)), anchor: centre)
                        .scaleEffect(max(Self.pop(t), 0.001), anchor: centre).opacity(min(t * 4, 1))
                }
            }
            lines(size, played, bands: list.bands, startX: list.linesStart)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    // MARK: Underline and strikethrough: the bar draws itself

    /// How much of a bar shows at `played`: none for a moment, then drawn
    /// steadily left to right (0 and 1 are at rest: all of it).
    static func barReveal(played: Double) -> Double {
        guard played > 0, played < 1 else { return 1 }
        // The keyframe already eases in and out.
        return min(max((played - 0.15) / 0.8, 0), 1)
    }

    private func rule(_ size: CGSize, _ played: Double, bar: ClosedRange<Double>) -> some View {
        let band = CGRect(x: 0, y: bar.lowerBound, width: 1, height: bar.upperBound - bar.lowerBound).scaled(size)
        let start = size.width * 0.08
        return ZStack(alignment: .topLeading) {
            cut(size, CGRect(x: 0, y: bar.lowerBound, width: 1, height: bar.upperBound - bar.lowerBound), inverted: true)
            cut(size, CGRect(x: start / size.width, y: bar.lowerBound,
                             width: (1 - start / size.width) * Self.barReveal(played: played), height: bar.upperBound - bar.lowerBound))
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    // MARK: Code: the slash blinks like a caret

    static let slash = CGRect(x: 0.37, y: 0, width: 0.26, height: 1)

    private func caret(_ size: CGSize, _ progress: Double) -> some View {
        ZStack(alignment: .topLeading) {
            cut(size, Self.slash, inverted: true)
            cut(size, Self.slash).opacity(1 - progress)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

/// The three lists: where their marks and lines are, row by row.
enum GlyphList: Equatable {
    case bullets, numbers, checks

    /// The width of the marks on the left.
    var marks: Double {
        switch self {
        case .bullets: 0.23
        case .numbers: 0.28
        case .checks: 0.43
        }
    }

    var rows: [ClosedRange<Double>] {
        switch self {
        case .bullets: [0.0...0.32, 0.32...0.67, 0.67...1.0]
        case .numbers: [0.0...0.35, 0.35...0.65, 0.65...1.0]
        case .checks: [0.0...0.5, 0.5...1.0]
        }
    }

    var bands: [ClosedRange<Double>] {
        switch self {
        case .bullets: [0.1186...0.2090, 0.4520...0.5424, 0.7910...0.8757]
        case .numbers: [0.1709...0.2513, 0.4673...0.5477, 0.7638...0.8442]
        case .checks: [0.2198...0.2888, 0.7069...0.7759]
        }
    }

    var linesStart: Double {
        switch self {
        case .bullets: 0.2955
        case .numbers: 0.3239
        case .checks: 0.4870
        }
    }
}

private extension CGRect {
    /// A rect in fractions of a frame, in points of `size`.
    func scaled(_ size: CGSize) -> CGRect {
        CGRect(x: minX * size.width, y: minY * size.height, width: width * size.width, height: height * size.height)
    }
}
