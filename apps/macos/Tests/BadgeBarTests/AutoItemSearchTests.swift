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

    /// Runs a search to its end. Returns the index the icon ends up at and how often it was added.
    private func place(in bar: MenuBar, offset: CGFloat = AutoItemSearch.defaultOffset) -> (index: Int, tries: Int, offset: CGFloat) {
        var search = AutoItemSearch(anchor: bar.frame(bar.added), screen: screen, offset: offset)
        for tries in 1...50 {
            let result = bar.adding(at: search.position)
            let outcome = search.landed([result.icon], anchor: result.anchor)
            if outcome == .retry { continue }
            return (bar.positions.filter { $0 <= search.position }.count, tries, search.offset)
        }
        XCTFail("never finished")
        return (-1, 50, 0)
    }

    func testFirstTryWhenPositionsAreAsExpected() {
        let result = place(in: MenuBar(positions: [180, 225, 248, 288, 310, 350], added: 5))
        XCTAssertEqual(result.index, 6)
        XCTAssertEqual(result.tries, 1)
    }

    func testFindsANarrowGapBetweenOtherIcons() {
        // As on a real menu bar: only 285 up to 288 is between the added icon and the next one.
        let bar = MenuBar(positions: [180, 225, 248, 285, 288, 310, 350], added: 3)
        for offset: CGFloat in [-200, 0, 61, 160, 300] {
            XCTAssertEqual(place(in: bar, offset: offset).index, 4, "from offset \(offset)")
        }
    }

    func testRemembersWhatWorked() {
        let bar = MenuBar(positions: [180, 225, 248, 285, 288, 310, 350], added: 3)
        let first = place(in: bar)
        XCTAssertEqual(place(in: bar, offset: first.offset).tries, 1)
    }

    func testSettlesOnTheLeftWhenThereIsNoGap() {
        let result = place(in: MenuBar(positions: [180, 285, 285, 285, 310], added: 1))
        XCTAssertEqual(result.index, 4)
    }

    func testStopsWhenMacOSNeverShowsTheIcons() {
        var search = AutoItemSearch(anchor: NSRect(x: 1000, y: 923, width: 33, height: 33), screen: screen)
        var tries = 0
        while tries < 50, search.landed(nil, anchor: NSRect(x: 1000, y: 923, width: 33, height: 33)) == .retry { tries += 1 }
        XCTAssertLessThan(tries, 15)
    }
}
