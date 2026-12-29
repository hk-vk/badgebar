import AppKit

/// Finds where to ask macOS to put the icons of badged apps that weren't added, so they appear
/// just left of the ones that were.
///
/// macOS orders menu bar items by a "preferred position" that grows towards the left. It's close
/// to an item's distance from the screen's right edge, but not the same, and macOS doesn't say
/// what it is for items already there. So this starts from an estimate, and narrows it down from
/// where a blank item lands.
struct AutoItemSearch {
    /// A position that works. It keeps working while the icons around it come and go, until the
    /// added icons are moved.
    struct Spot: Equatable {
        var position: CGFloat
        /// The space other icons take up between the added icons and this spot, when that can't be
        /// avoided.
        var gap: CGFloat = 0
    }

    enum Step: Equatable {
        /// Put the blank item at `position` next.
        case tryNext
        case found(Spot)
        /// macOS has no room to show the item.
        case noRoom
    }

    /// How far a position usually is from the distance to the right edge, as measured on macOS 27.
    private static let usualOffset: CGFloat = 61
    /// How far apart neighbouring icons can be and still count as side by side.
    private static let tolerance: CGFloat = 8
    /// The most to move by at once. A menu bar hider can push icons thousands of points away.
    private static let maxStep: CGFloat = 100
    private static let maxAttempts = 12
    /// How often macOS can hide the item before there must be no room for it, unless it did show up
    /// on the right of the added icons.
    private static let maxHidden = 3

    private(set) var position: CGFloat
    /// The closest position known to land right of the added icons.
    private var tooFarRight: CGFloat?
    /// The closest one known to land too far to their left, or so far that macOS hides it.
    private var tooFarLeft: CGFloat?
    /// The closest one to their left that macOS does show.
    private var fallback: Spot?
    private(set) var attempts = 0
    private var hidden = 0

    init(anchor: NSRect, screen: NSRect) {
        position = Self.estimate(anchor: anchor, screen: screen)
    }

    static func estimate(anchor: NSRect, screen: NSRect) -> CGFloat {
        max(1, screen.maxX - anchor.minX - usualOffset)
    }

    /// Takes in where the blank item landed, or nil if macOS isn't showing it.
    mutating func landed(_ item: NSRect?, existing: [NSRect] = [], anchor: NSRect) -> Step {
        attempts += 1
        // Items macOS is hiding are all reported at the same place, on top of each other.
        let item = item.flatMap { min($0.maxX, anchor.maxX) - max($0.minX, anchor.minX) > Self.tolerance ? nil : $0 }
        let error = item.map { Self.error(of: [$0], existing: existing, anchor: anchor) } ?? -Self.maxStep
        if error == 0 { return .found(Spot(position: position)) }
        if error > 0 {
            tooFarRight = position
        } else {
            tooFarLeft = position
            if item == nil { hidden += 1 } else { fallback = Spot(position: position, gap: -error) }
        }

        var isDone = attempts >= Self.maxAttempts
        if let tooFarRight, let tooFarLeft {
            isDone = isDone || tooFarLeft - tooFarRight < 1
            position = (tooFarRight + tooFarLeft) / 2
        } else {
            isDone = isDone || hidden >= Self.maxHidden
            position = max(1, position + min(max(error, -Self.maxStep), Self.maxStep))
        }
        guard isDone else { return .tryNext }
        return fallback.map { .found($0) } ?? .noRoom
    }

    /// Whether new icons are beside the added ones, or as close as they can get.
    static func isPlaced(_ new: [NSRect], existing: [NSRect] = [], anchor: NSRect, gap: CGFloat = 0) -> Bool {
        let error = error(of: new, existing: existing, anchor: anchor)
        return error == 0 || (gap > 0 && error < 0 && -error <= gap + tolerance)
    }

    /// How far new icons are from where they belong: positive when one is right of the added
    /// icons, negative when one is too far left, 0 when they're in place. Existing ones they can
    /// sit behind are allowed for.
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
