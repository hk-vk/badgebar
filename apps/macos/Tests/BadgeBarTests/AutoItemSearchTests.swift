import AppKit
import XCTest
@testable import BadgeBar

/// Icons of badged apps that weren't added belong just left of the added ones, whatever positions
/// macOS keeps for the icons around them.
final class AutoItemSearchTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 0, width: 1470, height: 956)

    /// A menu bar of 33-point icons ending at x = 1200, with the position macOS keeps for each,
    /// right to left. `added` is the index of the added icon.
    private struct MenuBar {
        var positions: [CGFloat]
        var added: Int

        func frame(_ index: Int) -> NSRect { NSRect(x: 1200 - 33 * CGFloat(index + 1), y: 923, width: 33, height: 33) }

        /// Where a new icon and the added one end up. Equal positions put the new one on the left.
        func adding(at position: CGFloat) -> (icon: NSRect, anchor: NSRect) {
            let index = positions.filter { $0 <= position }.count
            return (frame(index), frame(index <= added ? added + 1 : added))
        }
    }

    /// Runs a search to its end. Returns the index the spot is at and the spot.
    private func search(_ bar: MenuBar) throws -> (index: Int, spot: AutoItemSearch.Spot) {
        var search = AutoItemSearch(anchor: bar.frame(bar.added), screen: screen)
        for _ in 1...50 {
            let landing = bar.adding(at: search.position)
            switch search.landed(landing.icon, anchor: landing.anchor) {
            case .tryNext: continue
            case let .found(spot): return (bar.positions.filter { $0 <= spot.position }.count, spot)
            case .noRoom: XCTFail("no room"); throw CancellationError()
            }
        }
        XCTFail("never finished")
        throw CancellationError()
    }

    private let anchor = NSRect(x: 1000, y: 923, width: 33, height: 33)

    private func icon(at x: CGFloat) -> NSRect { NSRect(x: x, y: 923, width: 33, height: 33) }

    func testFindsTheSpotLeftOfTheAddedIcon() throws {
        XCTAssertEqual(try search(MenuBar(positions: [180, 225, 248, 288, 310, 350], added: 5)).index, 6)
    }

    func testFindsANarrowGapBetweenOtherIcons() throws {
        // As on a real menu bar: only 285 up to 288 is between the added icon and the next one.
        let around: [CGFloat] = [180, 225, 248, 285, 288, 310, 350]
        XCTAssertEqual(try search(MenuBar(positions: around, added: 3)).index, 4)
        // Far from what the distance suggests, on either side.
        XCTAssertEqual(try search(MenuBar(positions: around.map { $0 - 170 }, added: 3)).index, 4)
        XCTAssertEqual(try search(MenuBar(positions: around.map { $0 + 300 }, added: 3)).index, 4)
    }

    func testASpotStaysGoodWhenIconsOnTheRightComeAndGo() throws {
        let spot = try search(MenuBar(positions: [180, 225, 248, 285, 288, 310], added: 3)).spot
        let landing = MenuBar(positions: [225, 285, 288, 310], added: 1).adding(at: spot.position)
        XCTAssertTrue(AutoItemSearch.isPlaced([landing.icon], anchor: landing.anchor))
    }

    func testSettlesOnTheLeftWhenThereIsNoGap() throws {
        let bar = MenuBar(positions: [180, 285, 285, 285, 310], added: 1)
        let found = try search(bar)
        XCTAssertEqual(found.index, 4)
        let landing = bar.adding(at: found.spot.position)
        XCTAssertTrue(AutoItemSearch.isPlaced([landing.icon], anchor: landing.anchor, gap: found.spot.gap))
        XCTAssertFalse(AutoItemSearch.isPlaced([landing.icon], anchor: landing.anchor))
    }

    func testGivesUpWhenThereIsNoRoom() {
        var search = AutoItemSearch(anchor: anchor, screen: screen)
        var tries = 1
        while tries < 50, search.landed(nil, anchor: anchor) == .tryNext { tries += 1 }
        XCTAssertLessThan(tries, 5)
    }

    func testNarrowsDownPastPositionsMacOSHides() {
        // Everything from 288 is hidden, and only 285 up to 288 is beside the added icon.
        XCTAssertEqual(outcome(beside: 285..<288, hiddenFrom: 288), .found)
    }

    func testAHiddenPositionIsNeverTheAnswer() {
        XCTAssertEqual(outcome(beside: 285..<285, hiddenFrom: 285), .noRoom)
    }

    private enum End { case found, noRoom }

    private func outcome(beside: Range<CGFloat>, hiddenFrom: CGFloat) -> End? {
        var search = AutoItemSearch(anchor: anchor, screen: screen)
        for _ in 1...50 {
            let position = search.position
            let frame = beside.contains(position) ? icon(at: 967) : position >= hiddenFrom ? nil : icon(at: 1033)
            switch search.landed(frame, anchor: anchor) {
            case .tryNext: continue
            case let .found(spot): return beside.contains(spot.position) ? .found : nil
            case .noRoom: return .noRoom
            }
        }
        return nil
    }

    func testIconsStackedOnEachOtherAreHidden() {
        var search = AutoItemSearch(anchor: anchor, screen: screen)
        XCTAssertEqual(search.landed(anchor, anchor: anchor), .tryNext)
        XCTAssertEqual(search.landed(anchor, anchor: anchor), .tryNext)
        XCTAssertEqual(search.landed(anchor, anchor: anchor), .noRoom)
    }

    func testFindsAnIconHiddenBehindAnExistingOne() {
        XCTAssertFalse(AutoItemSearch.isPlaced([icon(at: 300)], existing: [icon(at: 967)], anchor: anchor))
        XCTAssertTrue(AutoItemSearch.isPlaced([icon(at: 934)], existing: [icon(at: 967)], anchor: anchor))
    }

    func testIgnoresIconsTheUserMoved() {
        XCTAssertTrue(AutoItemSearch.isPlaced([icon(at: 967)], existing: [icon(at: 1033), icon(at: 200)], anchor: anchor))
    }
}
