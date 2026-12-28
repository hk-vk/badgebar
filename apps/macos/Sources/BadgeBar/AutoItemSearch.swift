import AppKit

/// Finds where to ask macOS to put the icons of badged apps that weren't added, so they appear
/// just left of the ones that were.
///
/// macOS orders menu bar items by a "preferred position" that grows towards the left. It's close
/// to an item's distance from the screen's right edge, but not the same, and macOS doesn't say
/// what it is for items already there. So this starts from an estimate, and narrows it down from
/// where the icons land.
struct AutoItemSearch {
    enum Outcome {
        /// The icons are where they belong.
        case placed
        /// Add the icons again at `position`, and check again.
        case retry
        /// No position puts them right beside the added icons. Add them at `position`, the best
        /// one there is, and leave them there.
        case settle
    }

    /// What worked, to start from next time.
    struct Result: Equatable {
        /// How far a position is from the distance to the right edge. The default was measured on
        /// macOS 27.
        var offset: CGFloat = 61
        /// The space other icons take up between the added icons and these, when that can't be
        /// avoided.
        var gap: CGFloat = 0
    }

    /// How far apart neighbouring icons can be and still count as side by side.
    private static let tolerance: CGFloat = 8
    /// The most to move by at once. A menu bar hider can push icons thousands of points away.
    private static let maxStep: CGFloat = 100
    private static let maxAttempts = 12
    /// How often macOS can leave the icons out before there must be no room for them.
    private static let maxHidden = 4

    private(set) var position: CGFloat
    /// Set once a search ends with something worth starting from next time.
    private(set) var result: Result?
    private let start: CGFloat
    private var gap: CGFloat
    private var distance: CGFloat
    private let screen: NSRect
    /// The closest position known to land right of the added icons.
    private var tooFarRight: CGFloat?
    /// The closest one known to land too far to their left, and by how much.
    private var tooFarLeft: (position: CGFloat, gap: CGFloat)?
    private var attempts = 0
    private var hidden = 0

    init(anchor: NSRect, screen: NSRect, last: Result = Result()) {
        self.screen = screen
        distance = screen.maxX - anchor.minX
        start = max(1, distance - last.offset)
        position = start
        gap = last.gap
    }

    /// Takes in where the new icons landed. `new` has the ones macOS is showing, which can be none
    /// when there's no room. `existing` are the ones that were already there.
    mutating func landed(_ new: [NSRect], existing: [NSRect] = [], anchor: NSRect) -> Outcome {
        let error = new.isEmpty ? -Self.maxStep : Self.error(of: new, existing: existing, anchor: anchor)
        if !new.isEmpty {
            // Icons to the left don't move the added ones, so this is where they really are.
            if error <= Self.tolerance { distance = screen.maxX - anchor.minX }
            if abs(error) <= Self.tolerance { return finish(.placed, gap: 0) }
            if gap > 0, error < 0, -error <= gap + Self.tolerance { return finish(.placed, gap: gap) }
        }

        attempts += 1
        if new.isEmpty { hidden += 1 }
        if hidden >= Self.maxHidden {
            position = start
            return .settle
        }
        // macOS may have put them back where they were before instead of at the position asked
        // for, so the first miss says nothing about the position.
        if attempts == 1 { return .retry }

        if error > 0 { tooFarRight = position } else { tooFarLeft = (position, new.isEmpty ? 0 : -error) }
        let isLast = attempts >= Self.maxAttempts
        switch (tooFarRight, tooFarLeft) {
        case let (right?, left?) where left.position - right < 1 || isLast:
            position = left.position
            return left.gap > 0 ? finish(.settle, gap: left.gap) : .settle
        case let (right?, left?):
            position = (right + left.position) / 2
        default:
            if isLast {
                position = start
                return .settle
            }
            position = max(1, position + min(max(error, -Self.maxStep), Self.maxStep))
        }
        return .retry
    }

    private mutating func finish(_ outcome: Outcome, gap: CGFloat) -> Outcome {
        result = Result(offset: distance - position, gap: gap)
        return outcome
    }

    /// How far the new icons are from where they belong: positive when one is right of the added
    /// icons, negative when one is too far left. Existing ones they can sit behind are allowed for.
    private static func error(of new: [NSRect], existing: [NSRect], anchor: NSRect) -> CGFloat {
        if let rightmost = new.map(\.maxX).max(), rightmost - anchor.minX > tolerance {
            return rightmost - anchor.minX
        }
        var edge = anchor.minX
        let icons = new.map { ($0, true) } + existing.filter { $0.maxX <= anchor.minX + tolerance }.map { ($0, false) }
        for (frame, isNew) in icons.sorted(by: { $0.0.maxX > $1.0.maxX }) {
            if edge - frame.maxX <= tolerance {
                edge = frame.minX
            } else if isNew {
                return frame.maxX - edge
            }
        }
        return 0
    }
}
