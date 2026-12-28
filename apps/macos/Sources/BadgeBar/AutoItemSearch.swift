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
        /// No position puts them right beside the added icons. Add them at `position`, the
        /// closest one that's still on the left, and leave them there.
        case settle
    }

    /// How far a position usually is from the distance to the right edge, as measured on macOS 27.
    static let defaultOffset: CGFloat = 61
    /// How far apart neighbouring icons can be and still count as side by side.
    private static let tolerance: CGFloat = 8
    /// The most to move by at once. A menu bar hider can push icons thousands of points away.
    private static let maxStep: CGFloat = 100
    private static let maxAttempts = 12

    private(set) var position: CGFloat
    private let distance: CGFloat
    /// The closest positions known to land right of the added icons, and too far to their left.
    private var tooFarRight: CGFloat?
    private var tooFarLeft: CGFloat?
    private var attempts = 0

    /// `offset` is the one that worked last time, if any.
    init(anchor: NSRect, screen: NSRect, offset: CGFloat = defaultOffset) {
        distance = screen.maxX - anchor.minX
        position = max(1, distance - offset)
    }

    /// What to start from next time.
    var offset: CGFloat { distance - position }

    /// Takes in where the icons landed. `icons` is nil when macOS isn't showing them, which
    /// happens when they're so far left that they don't fit.
    mutating func landed(_ icons: [NSRect]?, anchor: NSRect) -> Outcome {
        let error = icons.map { ($0.map(\.maxX).max() ?? anchor.minX) - anchor.minX } ?? -Self.maxStep
        if abs(error) <= Self.tolerance { return .placed }

        attempts += 1
        // macOS may have put them back where they were before instead of at the position asked
        // for, so the first miss says nothing about the position.
        if attempts == 1 { return .retry }

        if error > 0 { tooFarRight = position } else { tooFarLeft = position }
        switch (tooFarRight, tooFarLeft) {
        case let (right?, left?) where left - right < 1 || attempts >= Self.maxAttempts:
            position = left
            return .settle
        case let (right?, left?):
            position = (right + left) / 2
        default:
            if attempts >= Self.maxAttempts { return .settle }
            position = max(1, position + min(max(error, -Self.maxStep), Self.maxStep))
        }
        return .retry
    }
}
