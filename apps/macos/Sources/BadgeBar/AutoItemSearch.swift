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

    /// The leftmost added slot a spot was verified against, so moving it is caught before placing
    /// an auto item at a stale spot.
    struct Anchor: Equatable {
        var name: String
        var position: CGFloat
    }

    enum Plan: Equatable {
        /// Wait for added icons to finish laying out before deciding.
        case waitForAnchor
        /// Place using the saved spot, then verify once laid out.
        case useSaved(Spot)
        /// Place directly at a spot derived from an anchor's stored position, then verify.
        /// `bumpsGeneration` is true when replacing a stale saved spot.
        case tryDirect(Spot, bumpsGeneration: Bool)
        /// No saved spot or stored anchor position is available; search with probes.
        case search
    }

    enum Step: Equatable {
        /// Put the blank item at `position` next.
        case tryNext
        case found(Spot)
        /// macOS has no room to show the item.
        case noRoom
    }

    /// Nudges past the anchor's own preferred position so auto items stay on its left even when
    /// created together or when the anchor hides and reappears, while staying inside narrow gaps.
    static let directOffset: CGFloat = 0.25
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
    /// Screen distances at the bracket endpoints (when visible), to split closer to the target.
    private var rightDistance: CGFloat?
    private var leftDistance: CGFloat?
    private var lastWasRight: Bool?
    /// The closest one to their left that macOS does show.
    private var fallback: Spot?
    private(set) var attempts = 0
    private var hidden = 0

    init(anchor: NSRect, screen: NSRect, initialPosition: CGFloat? = nil) {
        position = initialPosition.map { max(1, $0) } ?? Self.estimate(anchor: anchor, screen: screen)
    }

    static func estimate(anchor: NSRect, screen: NSRect) -> CGFloat {
        max(1, screen.maxX - anchor.minX - usualOffset)
    }

    static func directSpot(leftOf position: CGFloat) -> Spot {
        Spot(position: position + directOffset)
    }

    /// Decides where to put pending auto items before creating them.
    static func plan(
        savedSpot: Spot?,
        savedAnchor: Anchor?,
        onScreenAnchor: (name: String?, position: CGFloat?)?,
        visibleSlots: [(name: String, position: CGFloat?)]
    ) -> Plan {
        if let anchor = onScreenAnchor {
            if let savedSpot {
                if let savedAnchor, let name = anchor.name, let pos = anchor.position {
                    if savedAnchor.name == name, savedAnchor.position == pos {
                        return .useSaved(savedSpot)
                    }
                    return .tryDirect(directSpot(leftOf: pos), bumpsGeneration: true)
                }
                if savedAnchor == nil, let pos = anchor.position, abs(savedSpot.position - pos) > 50 {
                    return .tryDirect(directSpot(leftOf: pos), bumpsGeneration: true)
                }
                return .useSaved(savedSpot)
            }
            if let pos = anchor.position {
                return .tryDirect(directSpot(leftOf: pos), bumpsGeneration: false)
            }
            return .search
        }

        // Before all added icons finish laying out (e.g. at launch), reuse a saved spot or
        // stored slot positions so auto items appear together with the added ones.
        if let savedSpot {
            if let savedAnchor {
                if let match = visibleSlots.first(where: { $0.name == savedAnchor.name }) {
                    if let pos = match.position, pos != savedAnchor.position {
                        return .tryDirect(directSpot(leftOf: pos), bumpsGeneration: true)
                    }
                    return .useSaved(savedSpot)
                }
                let positions = visibleSlots.compactMap { $0.position }
                if positions.count == visibleSlots.count, let maxPos = positions.max() {
                    return .tryDirect(directSpot(leftOf: maxPos), bumpsGeneration: true)
                }
            }
            return .useSaved(savedSpot)
        }

        let positions = visibleSlots.compactMap { $0.position }
        if !visibleSlots.isEmpty, positions.count == visibleSlots.count, let maxPos = positions.max() {
            return .tryDirect(directSpot(leftOf: maxPos), bumpsGeneration: false)
        }
        return .waitForAnchor
    }

    /// Takes in where the blank item landed, or nil if macOS isn't showing it.
    mutating func landed(_ item: NSRect?, existing: [NSRect] = [], anchor: NSRect) -> Step {
        attempts += 1
        // Items macOS is hiding are all reported at the same place, on top of each other.
        let item = item.flatMap { min($0.maxX, anchor.maxX) - max($0.minX, anchor.minX) > Self.tolerance ? nil : $0 }
        let error = item.map { Self.error(of: [$0], existing: existing, anchor: anchor) } ?? -Self.maxStep
        if error == 0 { return .found(Spot(position: position)) }

        let wentRight = error > 0
        let sameSide = lastWasRight == wentRight
        lastWasRight = wentRight

        // On the right, `error` includes the probe's own width; `item.minX - anchor.minX` matches
        // the left-side scale (anchor width plus any icons between them).
        let stepError: CGFloat
        if wentRight {
            let distance = item.map { max($0.minX - anchor.minX, Self.tolerance) } ?? error
            stepError = distance
            if tooFarRight.map({ position >= $0 }) ?? true {
                tooFarRight = position
                rightDistance = distance
            }
        } else {
            stepError = error
            if tooFarLeft.map({ position <= $0 }) ?? true {
                tooFarLeft = position
                leftDistance = item == nil ? nil : -error
            }
            if item == nil {
                hidden += 1
            } else if fallback.map({ -error <= $0.gap }) ?? true {
                fallback = Spot(position: position, gap: -error)
            }
        }

        var isDone = attempts >= Self.maxAttempts
        if let tooFarRight, let tooFarLeft {
            isDone = isDone || tooFarLeft - tooFarRight < 1
            let ratio: CGFloat
            if !sameSide, let rightDistance, let leftDistance, rightDistance + leftDistance > 0 {
                ratio = min(max(rightDistance / (rightDistance + leftDistance), 0.25), 0.75)
            } else {
                ratio = 0.5
            }
            position = tooFarRight + (tooFarLeft - tooFarRight) * ratio
        } else {
            isDone = isDone || hidden >= Self.maxHidden
            let next = max(1, position + min(max(stepError, -Self.maxStep), Self.maxStep))
            if next == position { isDone = true }
            position = next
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
