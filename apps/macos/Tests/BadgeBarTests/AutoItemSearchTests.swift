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

    /// Runs a search to its end. Returns the index the icon ends up at, how often it was added,
    /// and what to start from next time.
    private func place(
        in bar: MenuBar, last: AutoItemSearch.Result = .init()
    ) -> (index: Int, tries: Int, result: AutoItemSearch.Result?) {
        var search = AutoItemSearch(anchor: bar.frame(bar.added), screen: screen, last: last)
        for tries in 1...50 {
            let landing = bar.adding(at: search.position)
            let outcome = search.landed([landing.icon], anchor: landing.anchor)
            if outcome == .retry { continue }
            return (bar.positions.filter { $0 <= search.position }.count, tries, search.result)
        }
        XCTFail("never finished")
        return (-1, 50, nil)
    }

    private let anchor = NSRect(x: 1000, y: 923, width: 33, height: 33)

    private func icon(at x: CGFloat) -> NSRect { NSRect(x: x, y: 923, width: 33, height: 33) }

    func testFirstTryWhenPositionsAreAsExpected() {
        let placed = place(in: MenuBar(positions: [180, 225, 248, 288, 310, 350], added: 5))
        XCTAssertEqual(placed.index, 6)
        XCTAssertEqual(placed.tries, 1)
    }

    func testFindsANarrowGapBetweenOtherIcons() {
        // As on a real menu bar: only 285 up to 288 is between the added icon and the next one.
        let bar = MenuBar(positions: [180, 225, 248, 285, 288, 310, 350], added: 3)
        for offset: CGFloat in [-200, 0, 61, 160, 300] {
            XCTAssertEqual(place(in: bar, last: .init(offset: offset)).index, 4, "from offset \(offset)")
        }
    }

    func testRemembersWhatWorked() throws {
        let bar = MenuBar(positions: [180, 225, 248, 285, 288, 310, 350], added: 3)
        XCTAssertEqual(place(in: bar, last: try XCTUnwrap(place(in: bar).result)).tries, 1)
    }

    func testSettlesOnTheLeftOnceWhenThereIsNoGap() throws {
        let bar = MenuBar(positions: [180, 285, 285, 285, 310], added: 1)
        let first = place(in: bar)
        XCTAssertEqual(first.index, 4)
        let second = place(in: bar, last: try XCTUnwrap(first.result))
        XCTAssertEqual(second.index, 4)
        XCTAssertEqual(second.tries, 1)
    }

    func testNoRoomLeavesTheEstimateAlone() {
        var search = AutoItemSearch(anchor: anchor, screen: screen)
        let start = search.position
        var tries = 1
        while tries < 50, search.landed([], anchor: anchor) == .retry { tries += 1 }
        XCTAssertLessThan(tries, 6)
        XCTAssertEqual(search.position, start)
        XCTAssertNil(search.result)
    }

    func testFindsAnIconHiddenBehindAnExistingOne() {
        var search = AutoItemSearch(anchor: anchor, screen: screen)
        XCTAssertEqual(search.landed([icon(at: 300)], existing: [icon(at: 967)], anchor: anchor), .retry)
        XCTAssertEqual(search.landed([icon(at: 934)], existing: [icon(at: 967)], anchor: anchor), .placed)
    }

    func testIgnoresIconsTheUserMoved() {
        var search = AutoItemSearch(anchor: anchor, screen: screen)
        XCTAssertEqual(search.landed([icon(at: 967)], existing: [icon(at: 1033), icon(at: 200)], anchor: anchor), .placed)
    }
}
