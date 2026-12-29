import AppKit
import XCTest
@testable import BadgeBar

/// Redrawing a menu bar icon while the user drags it makes it shake.
@MainActor
final class BadgeEffectsTests: XCTestCase {
    func testNothingIsDrawnWhilePaused() {
        var drawn = 0
        var paused = false
        let effects = BadgeEffects(draw: { _, _ in drawn += 1 }, appearance: { _ in nil })
        effects.effect = .pulse
        effects.isReady = true
        effects.isPaused = { paused }
        effects.update(key: "auto.a", badge: Badge(label: "1"), look: "a") { _, _ in NSImage(size: NSSize(width: 18, height: 18)) }

        run(for: 0.3)
        XCTAssertGreaterThan(drawn, 1, "the effect plays")

        paused = true
        let before = drawn
        run(for: 0.3)
        XCTAssertEqual(drawn, before)

        paused = false
        run(for: 0.3)
        XCTAssertGreaterThan(drawn, before, "it carries on afterwards")
    }

    func testAnItemCanArriveWithoutItsEffect() {
        var drawn = 0
        let effects = BadgeEffects(draw: { _, _ in drawn += 1 }, appearance: { _ in nil })
        effects.effect = .pulse
        effects.isReady = true
        func update(_ label: String) {
            effects.update(key: "auto.a", badge: Badge(label: label), look: label, playsOnArrival: false) { _, _ in
                NSImage(size: NSSize(width: 18, height: 18))
            }
        }

        update("1")
        run(for: 0.3)
        XCTAssertEqual(drawn, 0)

        update("2")
        run(for: 0.3)
        XCTAssertGreaterThan(drawn, 1, "a higher count still plays")
    }

    private func run(for seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }
}
