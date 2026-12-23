import SwiftUI

/// One keyframe: target value and how long it takes to get there.
struct IconKeyframe: Sendable, Equatable {
    var value: Double
    var duration: Double

    init(_ value: Double, _ duration: Double) {
        self.value = value
        self.duration = duration
    }
}

/// Each icon moves like the thing it shows, and no two icons move alike: a
/// trash lid swings, a pin is pushed in, a flag waves, italic text slants,
/// a calendar page hops. Every property has its own keyframes; an empty track
/// stays at rest. Replayed when the trigger changes; skipped entirely with
/// Reduce Motion. All motions are 2D (no 3D turns) and end exactly at rest.
/// A symbol's filled variant (`trash.fill`) is the same icon and moves the
/// same; every other symbol Plico shows has its own entry in `catalogue`
/// (`IconMotionTests` checks both).
struct IconMotion: Sendable, Equatable {
    var anchor: UnitPoint = .center
    var angle: [IconKeyframe] = []
    var x: [IconKeyframe] = []
    var y: [IconKeyframe] = []
    var scale: [IconKeyframe] = []
    var scaleX: [IconKeyframe] = []
    var scaleY: [IconKeyframe] = []
    /// 1 is fully visible.
    var opacity: [IconKeyframe] = []
    /// Horizontal slant around the anchor: 0.2 leans the top 0.2 pt right per point of height.
    var shear: [IconKeyframe] = []

    private typealias K = IconKeyframe

    /// The icon a symbol shows: `trash.fill` is `trash`, `checkmark.square.fill` is `checkmark.square`.
    static func baseName(_ symbol: String) -> String {
        symbol.split(separator: ".").filter { $0 != "fill" }.joined(separator: ".")
    }

    static func forSymbol(_ symbol: String) -> IconMotion {
        catalogue[baseName(symbol)] ?? IconMotion(scale: [K(1.1, 0.1), K(0.975, 0.1), K(1, 0.1)])
    }

    static let catalogue: [String: IconMotion] = [
        // MARK: Sections and navigation
        "note.text": IconMotion(anchor: .topLeading, angle: [K(-6, 0.1), K(2, 0.08), K(0, 0.1)], y: [K(-1.5, 0.1), K(0, 0.18)]), // a page corner lifts
        "sun.max": IconMotion(angle: [K(45, 0.4), K(0, 0.001)], scale: [K(1.12, 0.16), K(1, 0.24)]), // rays turn (8 rays: 45° looks the same)
        "envelope": IconMotion(angle: [K(-6, 0.12), K(3, 0.1), K(0, 0.1)], y: [K(-3.5, 0.12), K(0.8, 0.1), K(0, 0.12)]), // takes off
        "trash": IconMotion(anchor: .top, angle: [K(-14, 0.08), K(9, 0.09), K(-4, 0.08), K(0, 0.1)], y: [K(-1.5, 0.08), K(0, 0.2)]), // the lid swings
        "gearshape": IconMotion(angle: [K(22.5, 0.1), K(22.5, 0.06), K(45, 0.1), K(0, 0.001)], scale: [K(0.94, 0.1), K(1, 0.16)]), // two clicks of half a tooth
        "sidebar.left": IconMotion(anchor: .leading, scaleX: [K(0.8, 0.12), K(1.05, 0.1), K(1, 0.1)]), // the panel opens from the edge
        "chevron.left": IconMotion(x: [K(-3, 0.08), K(0, 0.12)], opacity: [K(0.5, 0.08), K(1, 0.12)]), // a step back
        "chevron.right": IconMotion(x: [K(3, 0.08), K(0, 0.12)], opacity: [K(0.5, 0.08), K(1, 0.12)]), // a step forward
        "chevron.down": IconMotion(anchor: .top, y: [K(2.5, 0.1), K(0, 0.14)], scaleY: [K(0.85, 0.1), K(1, 0.14)]), // drops open
        "ellipsis": IconMotion(y: [K(-1.5, 0.07), K(1, 0.07), K(-0.5, 0.07), K(0, 0.08)], opacity: [K(0.6, 0.1), K(1, 0.18)]), // dots ripple
        "xmark": IconMotion(angle: [K(90, 0.2), K(0, 0.001)], scale: [K(0.85, 0.1), K(1, 0.1)]), // a quarter turn shut
        "xmark.circle": IconMotion(angle: [K(-90, 0.22), K(0, 0.001)], opacity: [K(0.5, 0.1), K(1, 0.12)]), // unscrews and fades
        "xmark.bin": IconMotion(anchor: .bottom, angle: [K(6, 0.08), K(0, 0.18)], scaleY: [K(0.8, 0.08), K(1.08, 0.1), K(1, 0.1)]), // stamped down
        "arrow.uturn.backward": IconMotion(angle: [K(-35, 0.14), K(6, 0.1), K(0, 0.12)], x: [K(-2, 0.14), K(0, 0.2)]), // turns back
        "arrow.clockwise": IconMotion(angle: [K(360, 0.55), K(0, 0.001)]), // one turn forward
        "clock.arrow.circlepath": IconMotion(angle: [K(-360, 0.55), K(0, 0.001)]), // one turn back in time

        // MARK: Sorting and filtering
        "arrow.up.arrow.down": IconMotion(y: [K(-2, 0.08), K(2, 0.1), K(0, 0.1)], scaleY: [K(0.9, 0.08), K(1.05, 0.1), K(1, 0.1)]), // swaps
        "line.3.horizontal.decrease": IconMotion(anchor: .top, scaleY: [K(0.7, 0.1), K(1.06, 0.1), K(1, 0.1)]), // the funnel squeezes
        "hand.draw": IconMotion(anchor: .bottom, angle: [K(-12, 0.07), K(10, 0.08), K(-5, 0.07), K(0, 0.1)]), // a hand waving
        "sparkles": IconMotion(angle: [K(18, 0.12), K(-6, 0.1), K(0, 0.12)], scale: [K(1.22, 0.12), K(0.96, 0.1), K(1, 0.12)],
                               opacity: [K(0.6, 0.06), K(1, 0.1), K(0.8, 0.08), K(1, 0.1)]), // twinkles
        "circle": IconMotion(scaleX: [K(1.15, 0.08), K(0.94, 0.08), K(1, 0.1)], scaleY: [K(0.88, 0.08), K(1.05, 0.08), K(1, 0.1)]), // wobbles like jelly
        "square": IconMotion(scaleX: [K(0.88, 0.08), K(1.06, 0.08), K(1, 0.1)], scaleY: [K(1.1, 0.08), K(0.95, 0.08), K(1, 0.1)]), // wobbles the other way
        "checkmark.circle": IconMotion(angle: [K(-10, 0.08), K(0, 0.2)], scale: [K(0.8, 0.08), K(1.12, 0.1), K(1, 0.1)]), // pressed, then done
        "checkmark.square": IconMotion(angle: [K(-8, 0.08), K(0, 0.18)], scale: [K(1.1, 0.08), K(1, 0.18)]), // ticked off
        "checkmark": IconMotion(anchor: .bottomLeading, scale: [K(0.6, 0.1), K(1.12, 0.1), K(1, 0.1)]), // drawn from its corner

        // MARK: Dates
        "calendar": IconMotion(anchor: .bottom, y: [K(-2.5, 0.1), K(0.6, 0.1), K(0, 0.12)], scaleY: [K(1.06, 0.1), K(0.96, 0.1), K(1, 0.12)]), // a page hops off
        "calendar.badge.clock": IconMotion(anchor: .top, angle: [K(-8, 0.05), K(8, 0.06), K(-6, 0.05), K(5, 0.05), K(0, 0.07)]), // an alarm ringing
        "sunrise": IconMotion(anchor: .bottom, y: [K(2.5, 0.1), K(-1.5, 0.16), K(0, 0.14)], opacity: [K(0.5, 0.1), K(1, 0.2)]), // the sun comes up
        "flag": IconMotion(anchor: .bottomLeading, shear: [K(0.25, 0.1), K(-0.15, 0.1), K(0.06, 0.08), K(0, 0.1)]), // waves in the wind
        "flag.checkered": IconMotion(anchor: .bottomLeading, angle: [K(-8, 0.1), K(4, 0.1), K(0, 0.1)], y: [K(-2.5, 0.1), K(0, 0.2)]), // planted at the finish

        // MARK: Priority: more marks, more urgency
        "exclamationmark": IconMotion(anchor: .bottom, y: [K(-2, 0.08), K(0, 0.14)]),
        "exclamationmark.2": IconMotion(anchor: .bottom, y: [K(-3, 0.08), K(0.5, 0.08), K(0, 0.12)], scale: [K(1.08, 0.08), K(1, 0.2)]),
        "exclamationmark.3": IconMotion(anchor: .bottom, x: [K(-0.8, 0.05), K(0.8, 0.05), K(-0.4, 0.05), K(0, 0.05)],
                                        y: [K(-3.5, 0.07), K(1, 0.07), K(-1.5, 0.07), K(0, 0.1)], scaleY: [K(1.15, 0.07), K(0.92, 0.07), K(1, 0.2)]),
        "exclamationmark.circle": IconMotion(scale: [K(1.18, 0.1), K(0.95, 0.1), K(1, 0.12)], opacity: [K(0.5, 0.06), K(1, 0.1), K(0.6, 0.06), K(1, 0.1)]), // blinks
        "exclamationmark.triangle": IconMotion(x: [K(-2.5, 0.05), K(2.5, 0.06), K(-1.5, 0.05), K(1, 0.05), K(0, 0.06)]), // shakes
        "photo.badge.exclamationmark": IconMotion(x: [K(1, 0.04), K(-1, 0.04), K(0, 0.06)], opacity: [K(0.3, 0.06), K(1, 0.06), K(0.5, 0.06), K(1, 0.08)]), // flickers

        // MARK: Mentions and sharing
        "envelope.open": IconMotion(anchor: .top, y: [K(1, 0.1), K(0, 0.2)], scaleY: [K(0.82, 0.1), K(1.06, 0.1), K(1, 0.1)]), // the flap opens
        "tray": IconMotion(anchor: .bottom, y: [K(1.5, 0.08), K(0, 0.2)], scaleX: [K(1.1, 0.08), K(1, 0.2)]), // something lands in it
        "tray.full": IconMotion(anchor: .bottom, scaleX: [K(1.12, 0.1), K(0.97, 0.1), K(1, 0.1)], scaleY: [K(0.9, 0.1), K(1.04, 0.1), K(1, 0.1)]), // bulges
        "at": IconMotion(angle: [K(-20, 0.1), K(8, 0.1), K(0, 0.1)], x: [K(1.5, 0.1), K(0, 0.2)]), // swirls
        "person.2": IconMotion(anchor: .bottom, angle: [K(-5, 0.09), K(5, 0.12), K(0, 0.1)], scaleX: [K(1.08, 0.12), K(1, 0.16)]), // two people lean in together
        "person.crop.circle.badge.plus": IconMotion(anchor: .bottomTrailing, x: [K(1, 0.1), K(0, 0.12)], scale: [K(1.14, 0.1), K(0.96, 0.09), K(1, 0.1)]), // someone joins, with a little hop
        "info.circle": IconMotion(anchor: .top, angle: [K(-7, 0.09), K(5, 0.1), K(-2, 0.09), K(0, 0.1)], scaleY: [K(1.05, 0.12), K(1, 0.14)]), // swings like a hanging sign
        "arrow.triangle.2.circlepath": IconMotion(angle: [K(180, 0.26), K(180, 0.05), K(360, 0.26), K(0, 0.001)]), // two half turns: in step
        "person.crop.circle": IconMotion(anchor: .bottom, y: [K(-1.5, 0.07), K(0, 0.07), K(-1, 0.07), K(0, 0.08)]), // a double hop hello
        "puzzlepiece.extension": IconMotion(angle: [K(-12, 0.1), K(4, 0.08), K(0, 0.1)], x: [K(-2.5, 0.1), K(0.6, 0.08), K(0, 0.1)], scale: [K(0.92, 0.1), K(1.03, 0.08), K(1, 0.1)]), // slots into place
        "arrow.up.right.square": IconMotion(x: [K(2.5, 0.1), K(0, 0.16)], y: [K(-2.5, 0.1), K(0, 0.16)]), // points out
        "arrow.up.forward.app": IconMotion(anchor: .bottomLeading, scale: [K(1.15, 0.1), K(0.97, 0.08), K(1, 0.1)]), // grows toward the other app
        "square.and.arrow.up": IconMotion(anchor: .bottom, y: [K(-3, 0.1), K(0.5, 0.1), K(0, 0.1)], opacity: [K(0.6, 0.1), K(1, 0.2)]), // sent up and away
        "square.and.pencil": IconMotion(angle: [K(-6, 0.14), K(0, 0.14)], x: [K(1.5, 0.07), K(-1, 0.07), K(1, 0.07), K(0, 0.08)],
                                        y: [K(-1, 0.07), K(1, 0.07), K(-0.5, 0.07), K(0, 0.08)]), // scribbles
        "checklist": IconMotion(anchor: .leading, x: [K(2.5, 0.1), K(-0.5, 0.08), K(0, 0.1)], scaleY: [K(0.9, 0.1), K(1, 0.18)]), // items tick by

        // MARK: Settings
        "externaldrive": IconMotion(y: [K(1, 0.05), K(-1, 0.05), K(0.5, 0.05), K(0, 0.05)]), // a disk humming
        "internaldrive": IconMotion(opacity: [K(0.55, 0.08), K(1, 0.08), K(0.7, 0.08), K(1, 0.08)]), // its light blinking
        "textformat": IconMotion(anchor: .bottom, scale: [K(1.14, 0.09), K(0.97, 0.09), K(1, 0.1)], shear: [K(-0.12, 0.09), K(0, 0.18)]),
        "character": IconMotion(y: [K(-2, 0.08), K(0, 0.1)], scaleX: [K(0.9, 0.08), K(1, 0.1)]), // a letter hops
        "character.book.closed": IconMotion(anchor: .leading, angle: [K(-5, 0.1), K(0, 0.18)], scaleX: [K(0.88, 0.1), K(1, 0.18)]), // the cover opens
        "circle.dashed": IconMotion(angle: [K(24, 0.18), K(-6, 0.1), K(0, 0.12)]), // a rounded wheel turns

        // MARK: Text formatting acts out its meaning
        "bold": IconMotion(scaleX: [K(1.22, 0.1), K(0.96, 0.1), K(1, 0.1)]), // gets fatter
        "italic": IconMotion(anchor: .bottom, shear: [K(-0.3, 0.1), K(0.08, 0.1), K(0, 0.1)]), // slants
        "underline": IconMotion(y: [K(1.5, 0.08), K(-0.5, 0.08), K(0, 0.1)], scaleX: [K(1.12, 0.08), K(1, 0.18)]),
        "strikethrough": IconMotion(x: [K(-1.5, 0.06), K(1.5, 0.07), K(0, 0.08)], scaleX: [K(0.85, 0.08), K(1.08, 0.08), K(1, 0.1)]), // crossed out
        "chevron.left.forwardslash.chevron.right": IconMotion(scaleX: [K(1.12, 0.1), K(1, 0.12)], shear: [K(0.2, 0.06), K(-0.2, 0.07), K(0, 0.08)]), // glitches like code
        "link": IconMotion(angle: [K(-25, 0.1), K(10, 0.1), K(0, 0.12)]), // a chain link swings
        "textformat.size.larger": IconMotion(anchor: .bottom, scale: [K(1.25, 0.1), K(0.95, 0.1), K(1, 0.1)]), // heading 1 grows
        "textformat.size": IconMotion(anchor: .bottom, scaleY: [K(1.2, 0.1), K(0.95, 0.1), K(1, 0.1)]), // heading 2 stands taller
        "textformat.size.smaller": IconMotion(anchor: .bottom, scale: [K(0.85, 0.1), K(1.05, 0.1), K(1, 0.1)]), // heading 3 ducks
        "text.quote": IconMotion(x: [K(-2, 0.08), K(1, 0.08), K(0, 0.1)], scale: [K(0.9, 0.08), K(1.05, 0.08), K(1, 0.1)]), // quote marks close in
        "list.bullet": IconMotion(anchor: .leading, x: [K(3, 0.1), K(-1, 0.1), K(0, 0.12)]), // items slide in
        "list.number": IconMotion(anchor: .leading, y: [K(-1.5, 0.06), K(1.5, 0.06), K(-0.8, 0.06), K(0, 0.08)]), // counts down the list
        "text.alignleft": IconMotion(x: [K(-2.5, 0.1), K(1, 0.1), K(0, 0.1)]),
        "text.alignright": IconMotion(x: [K(2.5, 0.1), K(-1, 0.1), K(0, 0.1)]),
        "text.aligncenter": IconMotion(scaleX: [K(0.75, 0.1), K(1.08, 0.1), K(1, 0.1)]), // gathers to the middle
        "text.badge.plus": IconMotion(anchor: .topTrailing, angle: [K(12, 0.1), K(0, 0.18)], scale: [K(1.2, 0.1), K(0.95, 0.08), K(1, 0.1)]), // the badge pops

        // MARK: Tables, columns and pictures
        "tablecells": IconMotion(anchor: .topLeading, scaleX: [K(1.1, 0.1), K(1, 0.16)], scaleY: [K(0.92, 0.1), K(1.06, 0.1), K(1, 0.1)]), // the grid grows
        "rectangle.split.1x2": IconMotion(scaleY: [K(1.15, 0.1), K(0.95, 0.1), K(1, 0.1)]), // rows stretch
        "rectangle.split.2x1": IconMotion(anchor: .leading, scaleX: [K(1.12, 0.1), K(1, 0.18)]), // columns stretch
        "rectangle.topthird.inset.filled": IconMotion(anchor: .top, scaleY: [K(1.12, 0.1), K(0.96, 0.08), K(1, 0.1)]), // the header thickens
        "rectangle.lefthalf.inset.filled": IconMotion(anchor: .leading, x: [K(-3, 0.1), K(1, 0.08), K(0, 0.1)]),
        "rectangle.righthalf.inset.filled": IconMotion(anchor: .trailing, x: [K(3, 0.1), K(-1, 0.08), K(0, 0.1)]),
        "rectangle.portrait.and.arrow.right": IconMotion(anchor: .trailing, x: [K(3, 0.1), K(0, 0.14)], opacity: [K(0.4, 0.1), K(1, 0.14)]), // steps out
        "minus.square": IconMotion(scaleY: [K(0.75, 0.08), K(1.06, 0.08), K(1, 0.1)]), // squeezed thinner
        "plus": IconMotion(angle: [K(90, 0.2), K(0, 0.001)], scale: [K(1.2, 0.1), K(0.95, 0.08), K(1, 0.1)]), // spins and grows
        "plus.circle": IconMotion(angle: [K(180, 0.25), K(0, 0.001)], scale: [K(0.85, 0.1), K(1.08, 0.1), K(1, 0.1)]), // a half turn in
        "plus.square.on.square": IconMotion(x: [K(2, 0.1), K(0, 0.16)], y: [K(2, 0.1), K(0, 0.16)], scale: [K(1.05, 0.1), K(1, 0.16)]), // a copy slides out
        "photo": IconMotion(anchor: .bottom, angle: [K(-6, 0.09), K(0, 0.14)], scale: [K(1.12, 0.09), K(1, 0.16)]), // a print held up
        "arrow.up.left.and.arrow.down.right": IconMotion(scale: [K(1.2, 0.1), K(0.96, 0.08), K(1, 0.1)]), // opens out
        "1.magnifyingglass": IconMotion(scale: [K(0.85, 0.1), K(1, 0.14)]), // back to actual size
        "magnifyingglass": IconMotion(x: [K(1.5, 0.08), K(0, 0.08), K(-1.5, 0.08), K(0, 0.08)], y: [K(0, 0.08), K(-1.5, 0.08), K(0, 0.08), K(0, 0.08)]), // searches around

        // MARK: Row tools
        "doc.on.doc": IconMotion(x: [K(-2, 0.08), K(0, 0.14)], y: [K(-2, 0.08), K(0, 0.14)]), // the copy fans out
        "doc.on.clipboard": IconMotion(y: [K(1.5, 0.08), K(-0.5, 0.08), K(0, 0.1)], scale: [K(0.92, 0.08), K(1, 0.18)]), // pressed onto the board
        "clipboard": IconMotion(anchor: .top, angle: [K(8, 0.08), K(-5, 0.08), K(2, 0.07), K(0, 0.08)]), // swings on its clip
        "doc.plaintext": IconMotion(anchor: .top, scaleY: [K(0.8, 0.1), K(1.04, 0.08), K(1, 0.1)], opacity: [K(0.5, 0.1), K(1, 0.18)]), // the page unrolls
        "doc.badge.plus": IconMotion(anchor: .bottomLeading, angle: [K(-9, 0.12), K(2, 0.1), K(0, 0.1)], scale: [K(1.12, 0.12), K(1, 0.16)]), // a page turned over
        "doc.text": IconMotion(angle: [K(6, 0.1), K(0, 0.18)], y: [K(-4, 0.1), K(0.8, 0.08), K(0, 0.1)]), // a file dropping in
        "scissors": IconMotion(anchor: .leading, angle: [K(-14, 0.07), K(10, 0.07), K(-4, 0.07), K(0, 0.08)]), // snips
        "pin": IconMotion(anchor: .bottom, angle: [K(-12, 0.1), K(0, 0.16)], y: [K(-4.5, 0.1), K(1, 0.07), K(0, 0.12)],
                          scaleY: [K(1.06, 0.1), K(0.84, 0.07), K(1, 0.14)]), // pushed in
        "pin.slash": IconMotion(anchor: .bottom, angle: [K(15, 0.1), K(0, 0.16)], y: [K(-3, 0.1), K(0, 0.16)], opacity: [K(0.5, 0.1), K(1, 0.16)]), // pulled out
        "tag": IconMotion(anchor: .topLeading, angle: [K(12, 0.1), K(-7, 0.1), K(3, 0.09), K(0, 0.1)]), // swings on its hole
        "tag.slash": IconMotion(anchor: .topLeading, x: [K(-2, 0.05), K(2, 0.06), K(0, 0.06)], opacity: [K(0.5, 0.08), K(1, 0.12)]), // shaken off
        "trash.slash": IconMotion(angle: [K(-8, 0.05), K(8, 0.06), K(-4, 0.05), K(0, 0.06)], scale: [K(0.92, 0.1), K(1, 0.12)]), // refuses
        "arrow.up": IconMotion(y: [K(-3, 0.09), K(0.8, 0.07), K(0, 0.1)], scaleY: [K(1.1, 0.09), K(1, 0.17)]),
        "arrow.down": IconMotion(y: [K(3, 0.09), K(-0.8, 0.07), K(0, 0.1)], scaleY: [K(1.1, 0.09), K(1, 0.17)]),
        "arrow.left": IconMotion(x: [K(-3, 0.09), K(0.8, 0.07), K(0, 0.1)], scaleX: [K(1.1, 0.09), K(1, 0.17)]),
        "arrow.right": IconMotion(x: [K(3, 0.09), K(-0.8, 0.07), K(0, 0.1)], scaleX: [K(1.1, 0.09), K(1, 0.17)]),
        // Moves to a line and squashes against it.
        "arrow.up.to.line": IconMotion(anchor: .top, y: [K(-2.5, 0.08), K(0, 0.14)], scaleY: [K(1, 0.08), K(0.82, 0.06), K(1, 0.1)]),
        "arrow.down.to.line": IconMotion(anchor: .bottom, y: [K(2.5, 0.08), K(0, 0.14)], scaleY: [K(1, 0.08), K(0.82, 0.06), K(1, 0.1)]),
        "arrow.left.to.line": IconMotion(anchor: .leading, x: [K(-2.5, 0.08), K(0, 0.14)], scaleX: [K(1, 0.08), K(0.82, 0.06), K(1, 0.1)]),
        "arrow.right.to.line": IconMotion(anchor: .trailing, x: [K(2.5, 0.08), K(0, 0.14)], scaleX: [K(1, 0.08), K(0.82, 0.06), K(1, 0.1)]),
    ]
}

private struct IconMotionState {
    var angle: Double = 0
    var x: Double = 0
    var y: Double = 0
    var scale: Double = 1
    var scaleX: Double = 1
    var scaleY: Double = 1
    var opacity: Double = 1
    var shear: Double = 0
}

/// Slants a view horizontally around an anchor, keeping the anchor in place.
private struct ShearEffect: GeometryEffect {
    var shear: Double
    let anchor: UnitPoint

    var animatableData: Double {
        get { shear }
        set { shear = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let pivot = size.height * anchor.y
        return ProjectionTransform(CGAffineTransform(a: 1, b: 0, c: shear, d: 1, tx: -shear * pivot, ty: 0))
    }
}

private struct IconMotionModifier<Trigger: Equatable & Sendable>: ViewModifier {
    let motion: IconMotion
    let trigger: Trigger
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            let motion = motion
            content.keyframeAnimator(initialValue: IconMotionState(), trigger: trigger) { view, state in
                view
                    .rotationEffect(.degrees(state.angle), anchor: motion.anchor)
                    .scaleEffect(x: state.scale * state.scaleX, y: state.scale * state.scaleY, anchor: motion.anchor)
                    .modifier(ShearEffect(shear: state.shear, anchor: motion.anchor))
                    .offset(x: state.x, y: state.y)
                    .opacity(state.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.angle) { for k in motion.angle { CubicKeyframe(k.value, duration: k.duration) } }
                KeyframeTrack(\.x) { for k in motion.x { CubicKeyframe(k.value, duration: k.duration) } }
                KeyframeTrack(\.y) { for k in motion.y { CubicKeyframe(k.value, duration: k.duration) } }
                KeyframeTrack(\.scale) { for k in motion.scale { CubicKeyframe(k.value, duration: k.duration) } }
                KeyframeTrack(\.scaleX) { for k in motion.scaleX { CubicKeyframe(k.value, duration: k.duration) } }
                KeyframeTrack(\.scaleY) { for k in motion.scaleY { CubicKeyframe(k.value, duration: k.duration) } }
                KeyframeTrack(\.opacity) { for k in motion.opacity { CubicKeyframe(k.value, duration: k.duration) } }
                KeyframeTrack(\.shear) { for k in motion.shear { CubicKeyframe(k.value, duration: k.duration) } }
            }
        }
    }
}

extension View {
    /// Plays the motion that suits `symbol` whenever `trigger` changes.
    func iconMotion<Trigger: Equatable & Sendable>(for symbol: String, on trigger: Trigger) -> some View {
        modifier(IconMotionModifier(motion: IconMotion.forSymbol(symbol), trigger: trigger))
    }
}

/// Incremented by button styles each time the pointer enters the button,
/// so icons animate on hover of the whole control, not just the glyph.
private struct HoverPulseKey: EnvironmentKey {
    static let defaultValue = 0
}

/// True while the pointer is over the button or row around an icon: icons
/// whose parts hold a pose (the trash lid) keep it while it's true.
private struct HoverActiveKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var snHoverPulse: Int {
        get { self[HoverPulseKey.self] }
        set { self[HoverPulseKey.self] = newValue }
    }

    var snHoverActive: Bool {
        get { self[HoverActiveKey.self] }
        set { self[HoverActiveKey.self] = newValue }
    }
}

/// SF Symbol that plays its own motion when its button or row is hovered
/// (`SymbolGlyph`: whole, or part by part). `size` nil keeps the font around
/// it. `hover` also plays it when the pointer is over the icon itself, for
/// icons that aren't in a Plico button; `onAppear` plays it once when it
/// shows (a warning, an empty state, a tick).
struct MotionIcon: View {
    let symbol: String
    var size: CGFloat? = 13
    var weight: Font.Weight = .regular
    var hover = false
    var onAppear = false
    @Environment(\.snHoverActive) private var hoverActive
    @State private var isOver = false
    @State private var appears = 0

    var body: some View {
        SymbolGlyph(symbol: symbol, active: hoverActive || isOver, trigger: appears)
            .modifier(OptionalFont(font: size.map { .system(size: $0, weight: weight) }))
            .onHover { inside in
                isOver = inside && hover
            }
            .onAppear {
                if onAppear { appears += 1 }
            }
    }
}

/// Sets a font only when there is one, so nil keeps the font around it.
private struct OptionalFont: ViewModifier {
    let font: Font?

    func body(content: Content) -> some View {
        if let font { content.font(font) } else { content }
    }
}

/// Makes a whole row play its icons' motions when the pointer enters it,
/// like Plico's buttons do (`MotionIcon` reads it).
private struct HoverPulseSource: ViewModifier {
    @State private var pulse = 0
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .environment(\.snHoverPulse, pulse)
            .environment(\.snHoverActive, isHovered)
            .onHover { inside in
                isHovered = inside
                if inside { pulse += 1 }
            }
    }
}

extension View {
    func snHoverPulseSource() -> some View {
        modifier(HoverPulseSource())
    }
}
