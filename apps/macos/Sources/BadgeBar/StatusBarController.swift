import AppKit
import Combine
import SwiftUI

/// Owns every menu bar item: one per tracked app, one per group, auto items for untracked
/// badged apps, and BadgeBar's own icon.
@MainActor
final class StatusBarController: NSObject {
    private enum Kind {
        case main
        case app(bundleID: String, name: String, tracked: Bool)
        case group(UUID)
    }

    private struct Spec {
        let key: String
        let kind: Kind
        let image: NSImage
        let tooltip: String
        let visible: Bool
        var badge: Badge? = nil
        /// Identifies everything that affects how the item looks, so animation frames drawn
        /// for it can be reused until it changes.
        var look: AnyHashable? = nil
        /// Draws the item with an attention effect, for items with a badge.
        var effect: ((BadgeEffect, CGFloat) -> NSImage)? = nil
    }

    /// Extra width around each icon. None: macOS already spaces separate items apart.
    private static let itemPadding: CGFloat = 0

    private let store: Store
    private let monitor: BadgeMonitor
    private let openSettings: (SidebarItem?) -> Void
    private let openGuide: () -> Void
    private let checkForUpdates: () -> Void
    /// Where the open menu came from, so its items can show a preview from the same icon.
    private var menuSource: NSStatusBarButton?
    /// Where that icon was clicked, in screen coordinates.
    private var menuClick: NSPoint?
    private let preview = PreviewPopover()
    private lazy var effects = BadgeEffects(
        draw: { [weak self] key, image in
            guard let item = self?.items[key], item.isVisible else { return }
            item.button?.image = image
        },
        appearance: { [weak self] key in self?.items[key]?.button?.effectiveAppearance }
    )

    private var items: [String: NSStatusItem] = [:]
    private var kinds: [String: Kind] = [:]
    /// The menu bar items that app and group items are shown in, under fixed autosave names.
    /// macOS remembers where each one sits (e.g. outside a menu bar hider like Hidden Bar), so
    /// arranging only changes which item each slot shows; slots are never renamed or re-added.
    /// macOS puts a new item left of the others, so higher numbers start further left.
    private var slots: [NSStatusItem] = []
    /// Slot numbers from left to right, as last seen on screen.
    private var slotOrder: [Int] = []
    /// Finds a spot next to the added icons for auto items, which wait until it's done.
    private var autoSearch: AutoItemSearch?
    /// The added icon the search looks for a spot next to.
    private weak var autoSearchAnchor: NSStatusItem?
    /// Where the search says to put the auto items that are waiting.
    private var autoFound: AutoItemSearch.Spot?
    /// A spot derived from the anchor slot's stored preferred position, used before saving.
    private var autoDirect: AutoItemSearch.Spot?
    /// Auto items that were added while no added icon was on screen, so they could be anywhere.
    private var autoUnplaced: Set<String> = []
    /// Auto items there was no room for, and when to look again.
    private var autoWithoutRoom: Set<String> = []
    private var autoRetry = Date.distantPast
    /// Whether the user is holding the mouse down in the menu bar, e.g. to ⌘-drag an icon.
    private var isArranging = false
    /// Whether the user ⌘-dragged an icon since the search for a spot started.
    private var hasDragged = false
    /// The auto item being ⌘-dragged and where the mouse was when that started.
    private var draggedAuto: (key: String, mouseX: CGFloat)?
    /// Holds back auto items until the added icons they wait for are on screen, for a while.
    private var autoWait: (keys: [String], until: Date)?
    private var cancellables: Set<AnyCancellable> = []

    init(
        store: Store,
        monitor: BadgeMonitor,
        openSettings: @escaping (SidebarItem?) -> Void,
        openGuide: @escaping () -> Void,
        checkForUpdates: @escaping () -> Void
    ) {
        self.store = store
        self.monitor = monitor
        self.openSettings = openSettings
        self.openGuide = openGuide
        self.checkForUpdates = checkForUpdates
        super.init()
        Self.forgetRenamedItems()
        effects.isPaused = { [weak self] in self?.checkArranging() ?? false }

        // @Published fires before the value changes, so hop to the next runloop turn
        // and coalesce bursts of changes into one rebuild.
        // Apps opening and quitting matter when icons hide for apps that aren't open.
        let workspace = NSWorkspace.shared.notificationCenter
        Publishers.Merge4(
            store.objectWillChange.map { _ in () },
            monitor.objectWillChange.map { _ in () },
            workspace.publisher(for: NSWorkspace.didLaunchApplicationNotification).map { _ in () },
            workspace.publisher(for: NSWorkspace.didTerminateApplicationNotification).map { _ in () }
        )
        .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
        .sink { [weak self] in self?.rebuild() }
        .store(in: &cancellables)

        // Dragging one of this app's icons can reach either monitor.
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in self?.mousePressed() }
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.mousePressed()
            return event
        }

        rebuild()
        effects.isReady = true
        // Badges that were there at launch only play when they repeat; pick those up now.
        if store.general.repeatBadgeEffect { rebuild() }
    }

    // MARK: - Building items

    func rebuild() {
        // The first time there are no icons yet that could be dragged.
        guard !effects.isReady || !checkArranging() else { return }
        if monitor.isTrusted {
            let canRead = Permissions.hasFullDiskAccess
            store.refreshAcknowledged(current: monitor.badges) { id in
                canRead ? NotificationDatabase.recent(for: [id], limit: 1).first?.date : nil
            }
        }
        // Badges the user marked as read stay hidden until the count goes up.
        let badges = store.visibleBadges(monitor.badges)
        let running = store.general.hideWhenNotRunning ? AppIcons.runningBundleIDs() : []
        effects.effect = store.general.badgeEffect
        effects.repeats = store.general.repeatBadgeEffect
        var specs: [Spec] = []

        for app in store.apps where app.groupID == nil {
            let badge = badges[app.bundleID]
            let appearance = app.appearance.resolved(store.general)
            let icon = AppIcons.menuBarIcon(for: app)
            specs.append(Spec(
                key: "app.\(app.bundleID)",
                kind: .app(bundleID: app.bundleID, name: app.name, tracked: true),
                image: BadgeRenderer.image(icon: icon, badge: badge, appearance: appearance),
                tooltip: tooltip(app.name, badge),
                visible: store.shouldShow(badge: badge, appearance: appearance, bundleIDs: [app.bundleID], running: running),
                badge: badge,
                look: [AnyHashable(app), AnyHashable(appearance), AnyHashable(badge)],
                effect: badge.map { Self.effectRenderer(icon: icon, badge: $0, appearance: appearance) }
            ))
        }

        for group in store.groups {
            let members = store.members(of: group)
            let memberBadges = members.compactMap { badges[$0.bundleID] }
            let badge = Badge.combine(memberBadges)
            let appearance = group.appearance.resolved(store.general)
            let icon = AppIcons.menuBarIcon(for: group)
            specs.append(Spec(
                key: "group.\(group.id.uuidString)",
                kind: .group(group.id),
                image: BadgeRenderer.image(icon: icon, badge: badge, appearance: appearance),
                tooltip: tooltip(group.name, badge),
                visible: store.shouldShow(badge: badge, appearance: appearance, bundleIDs: members.map(\.bundleID), running: running),
                badge: badge,
                look: [AnyHashable(group), AnyHashable(appearance), AnyHashable(badge)],
                effect: badge.map { Self.effectRenderer(icon: icon, badge: $0, appearance: appearance) }
            ))
        }

        if store.general.autoShowBadgedApps {
            for entry in monitor.entries where !store.isTracked(entry.bundleID) {
                guard let badge = badges[entry.bundleID] else { continue }
                let icon = AppIcons.menuBarIcon(for: entry.bundleID)
                specs.append(Spec(
                    key: "auto.\(entry.bundleID)",
                    kind: .app(bundleID: entry.bundleID, name: entry.name, tracked: false),
                    image: BadgeRenderer.image(icon: icon, badge: badge, appearance: BadgeAppearance()),
                    tooltip: tooltip(entry.name, badge),
                    visible: true,
                    badge: badge,
                    look: [AnyHashable(entry.bundleID), AnyHashable(badge)],
                    effect: Self.effectRenderer(icon: icon, badge: badge, appearance: BadgeAppearance())
                ))
            }
        }

        // Our own icon only appears when asked for, or when permission is missing and the
        // user needs a way back to set it up. Otherwise reopening the app opens Settings.
        let needsMain = store.general.showMainIcon || !monitor.isTrusted
        specs.insert(Spec(
            key: "main",
            kind: .main,
            image: BadgeRenderer.image(
                icon: AppIcons.symbol(monitor.isTrusted ? "app.badge" : "exclamationmark.triangle"),
                badge: nil,
                appearance: BadgeAppearance(emptyBehavior: .show)
            ),
            tooltip: monitor.isTrusted ? "BadgeBar" : "BadgeBar needs Accessibility access",
            visible: needsMain
        ), at: 0)

        applyItems(specs)
    }

    /// Draws an item's animation frames. The icon is shrunk to menu bar size on first use,
    /// so items that never animate don't pay for it.
    private static func effectRenderer(
        icon: NSImage,
        badge: Badge,
        appearance: BadgeAppearance
    ) -> (BadgeEffect, CGFloat) -> NSImage {
        var small: NSImage?
        return { effect, phase in
            let icon = small ?? BadgeRenderer.rasterized(icon)
            small = icon
            return BadgeRenderer.image(icon: icon, badge: badge, appearance: appearance, effect: effect, phase: phase)
        }
    }

    private func applyItems(_ specs: [Spec]) {
        let wanted = Set(specs.map(\.key))
        for (key, item) in items where !wanted.contains(key) {
            if preview.anchorKey == key { preview.close() }
            if Self.movedAutoItems[key] != nil { Self.saveMovedPosition(of: item, key: key) }
            // Slots are reused or removed in `assignSlots`.
            if !Self.isOrdered(key) { NSStatusBar.system.removeStatusItem(item) }
            items[key] = nil
            kinds[key] = nil
            effects.remove(key: key)
        }

        assignSlots(specs.map(\.key).filter(Self.isOrdered))

        let holdsAuto = !prepareAutoPlacement(specs)

        // macOS places each new item to the left of the existing ones, so create right to left.
        for spec in specs.reversed() where items[spec.key] == nil {
            let length = ceil(spec.image.size.width) + Self.itemPadding
            if Self.isAuto(spec.key) {
                if !holdsAuto || Self.movedAutoItems[spec.key] != nil {
                    items[spec.key] = makeAutoItem(key: spec.key, length: length)
                }
            } else {
                items[spec.key] = makeItem(key: spec.key, autosaveName: "\(Self.namePrefix).\(spec.key)", length: length)
            }
        }

        if !holdsAuto {
            autoFound = nil
            autoDirect = nil
        }

        for spec in specs {
            guard let item = items[spec.key] else { continue }
            kinds[spec.key] = spec.kind
            // An auto item showing up is enough to notice.
            effects.update(
                key: spec.key, badge: spec.badge, look: spec.look,
                playsOnArrival: !Self.isAuto(spec.key), render: spec.effect
            )
            if !effects.isAnimating(spec.key) { item.button?.image = spec.image }
            // A fixed width that hugs the image. Variable-length items add generous padding on
            // both sides, which spreads several badge icons too far apart.
            let length = ceil(spec.image.size.width) + Self.itemPadding
            if item.length != length { item.length = length }
            item.button?.toolTip = spec.tooltip
            item.button?.setAccessibilityLabel(spec.tooltip)
            if item.isVisible != spec.visible { Self.setVisible(spec.visible, item) }
        }
    }

    // MARK: - Remembered positions

    /// Copies of each item's spot in the menu bar, by autosave name.
    private static let savedPositionsKey = "savedStatusItemPositions"

    /// macOS remembers each item's spot by its autosave name. Demo mode uses its own names so
    /// moving its icons doesn't move the real ones.
    private static let namePrefix = Demo.isOn ? "BadgeBar.demo" : "BadgeBar"

    private static func positionKey(_ name: String) -> String {
        "NSStatusItem Preferred Position \(name)"
    }

    /// macOS forgets where an item sat when it's hidden, then shows it again at the far left,
    /// inside a menu bar hider's hidden section. Keeps a copy of the spot while the item is
    /// hidden and hands it back just before showing the item again.
    private static func setVisible(_ visible: Bool, _ item: NSStatusItem) {
        defer { item.isVisible = visible }
        guard let name = item.autosaveName else { return }
        if visible {
            restorePosition(of: name)
        } else if let position = UserDefaults.standard.object(forKey: positionKey(name)) as? Double {
            savePosition(position, of: name)
        }
    }

    private static func savePosition(_ position: Double, of name: String) {
        let defaults = UserDefaults.standard
        var saved = defaults.dictionary(forKey: savedPositionsKey) as? [String: Double] ?? [:]
        guard saved[name] != position else { return }
        saved[name] = position
        defaults.set(saved, forKey: savedPositionsKey)
    }

    /// Puts back the saved spot for an item macOS no longer has one for.
    private static func restorePosition(of name: String) {
        let defaults = UserDefaults.standard
        let key = positionKey(name)
        guard defaults.object(forKey: key) == nil else { return }
        let saved = (defaults.dictionary(forKey: savedPositionsKey) as? [String: Double])?[name]
        defaults.set(saved ?? farLeft, forKey: key)
    }

    /// Left of all other items, where macOS puts new ones anyway. Without any position, macOS moves
    /// an item far to the right whenever another item that has one is added.
    private static let farLeft: Double = 10_000

    /// Reads an item's stored preferred position from macOS, or from our backup while hidden.
    private static func storedPosition(of name: String) -> CGFloat? {
        let defaults = UserDefaults.standard
        if let position = defaults.object(forKey: positionKey(name)) as? Double, position > 0 {
            return CGFloat(position)
        }
        if let saved = defaults.dictionary(forKey: savedPositionsKey) as? [String: Double],
           let position = saved[name], position > 0 {
            return CGFloat(position)
        }
        return nil
    }

    private static func storedAnchor(of item: NSStatusItem) -> AutoItemSearch.Anchor? {
        guard let name = item.autosaveName, let position = storedPosition(of: name) else { return nil }
        return .init(name: name, position: position)
    }

    // MARK: - Dragging

    private func mousePressed() {
        guard !isArranging, Self.isMouseInMenuBar else { return }
        startArranging()
    }

    /// Whether the mouse is held down on the menu bar. Changing an item while it's being dragged
    /// makes it shake or drops it, so nothing changes until the button is up, even if the drag
    /// leaves the menu bar.
    private func checkArranging() -> Bool {
        if !isArranging, Self.isMouseHeld, Self.isMouseInMenuBar { startArranging() }
        return isArranging
    }

    private func startArranging() {
        isArranging = true
        if NSEvent.modifierFlags.contains(.command) {
            hasDragged = true
            let x = NSEvent.mouseLocation.x
            draggedAuto = items.first { key, item in
                guard Self.isAuto(key), let frame = Self.frames(of: [item]).first else { return false }
                return frame.minX...frame.maxX ~= x
            }.map { ($0.key, x) }
        }
        waitForRelease()
    }

    private func waitForRelease() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            guard !Self.isMouseHeld else {
                self.waitForRelease()
                return
            }
            self.isArranging = false
            if let dragged = self.draggedAuto {
                self.draggedAuto = nil
                if abs(NSEvent.mouseLocation.x - dragged.mouseX) > 10 { self.keepAutoItem(dragged.key) }
            }
            self.rebuild()
        }
    }

    /// Leaves an auto item where the user dragged it, now and the next time it's added. Dragging it
    /// back next to the added icons undoes that.
    private func keepAutoItem(_ key: String) {
        guard let item = items[key], let name = item.autosaveName else { return }
        Self.movedAutoItems[key] = name
        whenLaidOut({ [item] }) { [weak self] in
            guard let self, let frame = Self.frames(of: [item]).first,
                  let anchor = Self.leftmost(of: self.slots.filter(\.isVisible)),
                  AutoItemSearch.isPlaced([frame], existing: self.autoFrames(except: [key]), anchor: anchor.frame)
            else { return }
            Self.movedAutoItems[key] = nil
        }
    }

    private static var isMouseHeld: Bool { NSEvent.pressedMouseButtons & 1 != 0 }

    private static var isMouseInMenuBar: Bool {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.contains {
            $0.frame.minX...$0.frame.maxX ~= mouse.x
                && PreviewPopover.menuBarBottom(of: $0)...$0.frame.maxY ~= mouse.y
        }
    }

    // MARK: - Auto items

    private static let autoSpotKey = "autoItemSpot"
    private static let autoAnchorKey = "autoItemAnchor"
    private static let autoGenerationKey = "autoItemGeneration"

    private static func isAuto(_ key: String) -> Bool { key.hasPrefix("auto.") }

    /// Where auto items went last time.
    private static var autoSpot: AutoItemSearch.Spot? {
        get {
            guard let saved = UserDefaults.standard.array(forKey: autoSpotKey) as? [Double], saved.count == 2 else { return nil }
            return .init(position: saved[0], gap: saved[1])
        }
        set { UserDefaults.standard.set(newValue.map { [Double($0.position), Double($0.gap)] }, forKey: autoSpotKey) }
    }

    /// The anchor slot and stored preferred position `autoSpot` was verified against.
    private static var autoAnchor: AutoItemSearch.Anchor? {
        get {
            guard let saved = UserDefaults.standard.dictionary(forKey: autoAnchorKey),
                  let name = saved["name"] as? String,
                  let position = saved["position"] as? Double
            else { return nil }
            return .init(name: name, position: CGFloat(position))
        }
        set {
            if let newValue {
                let dict: [String: Any] = ["name": newValue.name, "position": Double(newValue.position)]
                UserDefaults.standard.set(dict, forKey: autoAnchorKey)
            } else {
                UserDefaults.standard.removeObject(forKey: autoAnchorKey)
            }
        }
    }

    /// Part of auto items' autosave names. macOS puts an item it has already placed back where it
    /// was, so items need new names to go somewhere else.
    private static var autoGeneration: Int {
        get { UserDefaults.standard.integer(forKey: autoGenerationKey) }
        set { UserDefaults.standard.set(newValue, forKey: autoGenerationKey) }
    }

    /// The autosave names of auto items the user dragged somewhere else, by key. macOS remembers
    /// where they are by those.
    private static var movedAutoItems: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "autoItemsMoved") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "autoItemsMoved") }
    }

    /// Keeps the spot of an auto item the user dragged, which macOS forgets once it's removed. When
    /// macOS didn't note the new spot, the item goes next to the added icons again.
    private static func saveMovedPosition(of item: NSStatusItem, key: String) {
        guard let name = item.autosaveName,
              let position = UserDefaults.standard.object(forKey: positionKey(name)) as? Double,
              position != autoSpot.map({ Double($0.position) })
        else {
            movedAutoItems[key] = nil
            return
        }
        savePosition(position, of: name)
    }

    /// Whether an item's menu or preview is open. Removing the item would close it.
    private func isInUse(_ key: String) -> Bool {
        items[key]?.menu != nil || preview.anchorKey == key
    }

    /// Gets ready to add auto items that are new, or that had no added icon to go next to before.
    /// Returns false when new ones have to wait: for the added icons to appear on screen (e.g. at
    /// launch), or for a spot to be found.
    private func prepareAutoPlacement(_ specs: [Spec]) -> Bool {
        guard autoSearch == nil else { return false }
        let moved = Self.movedAutoItems
        let auto = specs.map(\.key).filter { Self.isAuto($0) && moved[$0] == nil }
        autoUnplaced.formIntersection(auto)
        autoWithoutRoom.formIntersection(auto)
        let pending = auto.filter { items[$0] == nil || (autoUnplaced.contains($0) && !isInUse($0)) }
        let added = specs.filter { Self.isOrdered($0.key) && $0.visible }
        guard !pending.isEmpty, !added.isEmpty else {
            autoWait = nil
            autoUnplaced.formUnion(pending)
            return true
        }

        if autoFound != nil {
            autoWait = nil
            autoUnplaced.subtract(pending)
            // It needs no check, but items that are somewhere else have to be added again.
            removeAutoItems(pending)
            return true
        }

        let addedSlots = added.compactMap { items[$0.key] }
        let shown = addedSlots.filter { ($0.button?.window?.frame.height ?? 0) > 0 }
        let visibleSlots = addedSlots.compactMap { slot -> (name: String, position: CGFloat?)? in
            guard let name = slot.autosaveName else { return nil }
            return (name: name, position: Self.storedPosition(of: name))
        }

        var onScreen = shown.count == added.count ? Self.leftmost(of: shown) : nil
        var plan = AutoItemSearch.plan(
            savedSpot: Self.autoSpot,
            savedAnchor: Self.autoAnchor,
            onScreenAnchor: onScreen.map {
                (name: $0.item.autosaveName, position: $0.item.autosaveName.flatMap(Self.storedPosition(of:)))
            },
            visibleSlots: visibleSlots
        )

        if plan == .waitForAnchor {
            let keys = added.map(\.key) + pending
            if autoWait?.keys != keys { autoWait = (keys, Date(timeIntervalSinceNow: 2)) }
            if let autoWait, Date() < autoWait.until {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.rebuild() }
                return false
            }
            guard let anchor = Self.leftmost(of: shown) else {
                autoWait = nil
                autoUnplaced.formUnion(pending)
                return true
            }
            onScreen = anchor
            plan = AutoItemSearch.plan(
                savedSpot: Self.autoSpot,
                savedAnchor: Self.autoAnchor,
                onScreenAnchor: (
                    name: anchor.item.autosaveName,
                    position: anchor.item.autosaveName.flatMap(Self.storedPosition(of:))
                ),
                visibleSlots: visibleSlots
            )
        }

        autoWait = nil
        switch plan {
        case .waitForAnchor:
            return false
        case let .useSaved(spot):
            if autoWithoutRoom.isSuperset(of: pending),
               pending.allSatisfy({ items[$0] != nil }),
               Date() < autoRetry {
                return true
            }
            autoUnplaced.subtract(pending)
            checkAutoItems(pending, at: spot, saveOnSuccess: false, waitForSlots: onScreen == nil)
            return true
        case let .tryDirect(spot, bumpsGeneration):
            if !bumpsGeneration, autoWithoutRoom.isSuperset(of: pending),
               pending.allSatisfy({ items[$0] != nil }),
               Date() < autoRetry {
                return true
            }
            autoUnplaced.subtract(pending)
            if bumpsGeneration {
                Self.autoSpot = nil
                Self.autoAnchor = nil
                Self.autoGeneration += 1
                autoWithoutRoom.removeAll()
                removeAutoItems(pending)
            } else if pending.contains(where: { items[$0] != nil }) {
                Self.autoGeneration += 1
                removeAutoItems(pending)
            }
            autoDirect = spot
            checkAutoItems(pending, at: spot, saveOnSuccess: true, waitForSlots: onScreen == nil)
            return true
        case .search:
            guard let anchor = onScreen ?? Self.leftmost(of: shown) else {
                autoUnplaced.formUnion(pending)
                return true
            }
            autoUnplaced.subtract(pending)
            startAutoSearch(for: pending, anchor: anchor)
            return false
        }
    }

    /// The leftmost item that's on screen, and its screen. Items macOS isn't showing report a
    /// placeholder with no height, and ones a menu bar hider pushed away are off screen.
    private static func leftmost(of items: [NSStatusItem]) -> (item: NSStatusItem, frame: NSRect, screen: NSRect)? {
        items.compactMap { item in
            guard let window = item.button?.window, window.frame.height > 0 else { return nil }
            let frame = window.frame
            let screens = ([window.screen].compactMap { $0 } + NSScreen.screens).map(\.frame)
            return screens.first { $0.minX...$0.maxX ~= frame.midX }.map { (item, frame, $0) }
        }
        .min { $0.frame.minX < $1.frame.minX }
    }

    private static func frames(of items: [NSStatusItem]) -> [NSRect] {
        items.compactMap { $0.button?.window?.frame }.filter { $0.height > 0 }
    }

    private func autoFrames(except keys: [String] = []) -> [NSRect] {
        Self.frames(of: items.filter { Self.isAuto($0.key) && !keys.contains($0.key) }.map(\.value))
    }

    /// Items given the same position line up leftwards in the order they're created.
    private func makeAutoItem(key: String, length: CGFloat) -> NSStatusItem {
        if let name = Self.movedAutoItems[key] { return makeItem(key: key, autosaveName: name, length: length) }
        let generation = Self.autoGeneration
        let name = "\(Self.namePrefix).\(key)" + (generation > 0 ? ".\(generation)" : "")
        // macOS forgets this when an item is removed, so it's set for every new one.
        if let position = (autoFound ?? autoDirect ?? Self.autoSpot)?.position {
            UserDefaults.standard.set(Double(position), forKey: Self.positionKey(name))
        }
        return makeItem(key: key, autosaveName: name, length: length)
    }

    /// Calls back once macOS has laid out the items `current` returns: when all of them are on
    /// screen and nothing moves any more, or after a second. Waits for the user to finish dragging.
    private func whenLaidOut(
        _ current: @escaping () -> [NSStatusItem], waitForSlots: Bool = false,
        waited: TimeInterval = 0, last: [NSRect] = [],
        then done: @escaping () -> Void
    ) {
        let interval = 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + interval) { [weak self] in
            guard let self else { return }
            guard !self.checkArranging() else {
                self.whenLaidOut(current, waitForSlots: waitForSlots, then: done)
                return
            }
            let items = current()
            let frames = Self.frames(of: items)
            let visibleSlots = self.slots.filter(\.isVisible)
            let slotFrames = Self.frames(of: visibleSlots)
            let all = frames + slotFrames
            let slotsReady = !waitForSlots || slotFrames.count == visibleSlots.count
            let settled = frames.count == items.count && slotsReady && all == last && waited >= 0.15
            if settled || waited >= 1 {
                done()
            } else {
                self.whenLaidOut(current, waitForSlots: waitForSlots, waited: waited + interval, last: all, then: done)
            }
        }
    }

    /// Makes sure auto items added at the last spot are next to the added icons. They aren't when
    /// the added icons were moved since; then takes them out and looks for a new spot.
    private func checkAutoItems(
        _ pending: [String],
        at spot: AutoItemSearch.Spot,
        saveOnSuccess: Bool = false,
        waitForSlots: Bool = false
    ) {
        whenLaidOut({ [weak self] in pending.compactMap { self?.items[$0] } }, waitForSlots: waitForSlots) { [weak self] in
            guard let self else { return }
            let moved = Self.movedAutoItems
            let keys = pending.filter { self.items[$0] != nil && moved[$0] == nil }
            guard !keys.isEmpty else { return }
            guard self.autoSearch == nil, !keys.contains(where: self.isInUse),
                  let anchor = Self.leftmost(of: self.slots.filter(\.isVisible))
            else {
                self.autoUnplaced.formUnion(keys)
                return
            }
            let frames = Self.frames(of: keys.compactMap { self.items[$0] })
            if !frames.isEmpty, AutoItemSearch.isPlaced(
                frames, existing: self.autoFrames(except: keys), anchor: anchor.frame, gap: spot.gap
            ) {
                self.autoWithoutRoom.subtract(keys)
                if saveOnSuccess { Self.autoSpot = spot }
                Self.autoAnchor = Self.storedAnchor(of: anchor.item)
            } else if self.autoWithoutRoom.isSuperset(of: keys), Date() < self.autoRetry {
                self.autoUnplaced.formUnion(keys)
            } else {
                let anchorPos = anchor.item.autosaveName.flatMap(Self.storedPosition(of:))
                let directPos = anchorPos.map { AutoItemSearch.directSpot(leftOf: $0).position }
                if let directPos, directPos != spot.position {
                    self.startAutoSearch(for: keys, anchor: anchor, initialPosition: directPos)
                } else if frames.count <= 1 {
                    let existing = self.autoFrames(except: keys)
                    self.startAutoSearch(
                        for: keys,
                        anchor: anchor,
                        initialPosition: spot.position,
                        initialLanding: (frame: frames.first, existing: existing)
                    )
                } else {
                    self.startAutoSearch(for: keys, anchor: anchor)
                }
            }
        }
    }

    private func removeAutoItems(_ keys: [String]) {
        for key in keys {
            guard let item = items.removeValue(forKey: key) else { continue }
            NSStatusBar.system.removeStatusItem(item)
            effects.remove(key: key)
        }
    }

    /// Takes these auto items out and looks for a spot to add them at.
    private func startAutoSearch(
        for keys: [String],
        anchor: (item: NSStatusItem, frame: NSRect, screen: NSRect),
        initialPosition: CGFloat? = nil,
        initialLanding: (frame: NSRect?, existing: [NSRect])? = nil
    ) {
        removeAutoItems(keys)
        autoWithoutRoom.subtract(keys)
        Self.autoGeneration += 1
        var search = AutoItemSearch(anchor: anchor.frame, screen: anchor.screen, initialPosition: initialPosition)
        autoSearchAnchor = anchor.item
        hasDragged = false
        if let initialLanding {
            switch search.landed(initialLanding.frame, existing: initialLanding.existing, anchor: anchor.frame) {
            case .tryNext:
                break
            case let .found(spot):
                Self.autoSpot = spot
                Self.autoAnchor = Self.storedAnchor(of: anchor.item)
                finishAutoSearch(at: spot)
                return
            case .noRoom:
                let spot = Self.autoSpot ?? .init(position: AutoItemSearch.estimate(anchor: anchor.frame, screen: anchor.screen))
                finishAutoSearch(at: spot, hasRoom: false)
                return
            }
        }
        autoSearch = search
        continueAutoSearch()
    }

    /// Tries the search's next position with a blank item, so no icon jumps around meanwhile.
    private func continueAutoSearch() {
        guard let search = autoSearch else { return }
        let probe = NSStatusBar.system.statusItem(withLength: 0)
        let name = "\(Self.namePrefix).probe.\(Self.autoGeneration).\(search.attempts)"
        UserDefaults.standard.set(Double(search.position), forKey: Self.positionKey(name))
        probe.autosaveName = name

        whenLaidOut({ [probe] }) { [weak self] in
            guard let self, var search = self.autoSearch else { return }
            let landed = Self.frames(of: [probe]).first
            NSStatusBar.system.removeStatusItem(probe)
            guard let anchor = Self.leftmost(of: self.slots.filter(\.isVisible)) else {
                self.finishAutoSearch(at: nil)
                return
            }
            // What's known so far is no use when the added icons have moved.
            guard anchor.item === self.autoSearchAnchor, !self.hasDragged else {
                let direct = anchor.item.autosaveName
                    .flatMap(Self.storedPosition(of:))
                    .map { AutoItemSearch.directSpot(leftOf: $0).position }
                self.startAutoSearch(for: [], anchor: anchor, initialPosition: direct)
                return
            }
            let step = search.landed(landed, existing: self.autoFrames(), anchor: anchor.frame)
            self.autoSearch = search
            switch step {
            case .tryNext:
                self.continueAutoSearch()
            case let .found(spot):
                Self.autoSpot = spot
                Self.autoAnchor = Self.storedAnchor(of: anchor.item)
                self.finishAutoSearch(at: spot)
            case .noRoom:
                let spot = Self.autoSpot ?? .init(position: AutoItemSearch.estimate(anchor: anchor.frame, screen: anchor.screen))
                self.finishAutoSearch(at: spot, hasRoom: false)
            }
        }
    }

    /// Adds the auto items that were waiting for a spot. Without room for them they're tried again
    /// when something changes.
    private func finishAutoSearch(at spot: AutoItemSearch.Spot?, hasRoom: Bool = true) {
        autoSearch = nil
        autoFound = spot
        rebuild()
        guard !hasRoom else { return }
        let keys = items.keys.filter { Self.isAuto($0) && Self.movedAutoItems[$0] == nil }
        autoWithoutRoom.formUnion(keys)
        autoRetry = Date(timeIntervalSinceNow: 60)
        autoUnplaced.formUnion(keys)
    }

    // MARK: - Order

    /// App and group items follow the order set in Settings. Auto-shown items come and go, so
    /// they don't take part.
    private static func isOrdered(_ key: String) -> Bool {
        key.hasPrefix("app.") || key.hasPrefix("group.")
    }

    /// Shows app and group items in the menu bar slots, left to right in the given order.
    private func assignSlots(_ order: [String]) {
        while slots.count < order.count {
            slots.append(makeItem(key: "", autosaveName: "\(Self.namePrefix).slot.\(slots.count)"))
        }
        while slots.count > order.count, let slot = slots.popLast() {
            NSStatusBar.system.removeStatusItem(slot)
        }
        updateSlotOrder()

        for (key, index) in zip(order, slotOrder) {
            let slot = slots[index]
            guard items[key] !== slot else { continue }
            if preview.anchorKey == key { preview.close() }
            items[key] = slot
            slot.button?.identifier = NSUserInterfaceItemIdentifier(key)
            effects.redraw(key: key)
        }
    }

    /// Reads the slots' left-to-right order from the screen when macOS reports real, distinct
    /// positions. Otherwise (items hidden by a menu bar hider, or placeholder geometry) keeps
    /// the last known order, or falls back to stored preferred positions before first layout.
    private func updateSlotOrder() {
        let frames = slots.map { $0.button?.window?.frame ?? .zero }
        let positions = slots.map { $0.autosaveName.flatMap(Self.storedPosition(of:)) }
        slotOrder = Self.slotOrder(frames: frames, storedPositions: positions, previous: slotOrder)
    }

    /// Left-to-right slot indices: real screen frames when distinct, else previous order (new
    /// slots on the left), or stored preferred positions descending before first layout.
    nonisolated static func slotOrder(
        frames: [NSRect],
        storedPositions: [CGFloat?],
        previous: [Int]
    ) -> [Int] {
        if frames.allSatisfy({ $0.height > 0 }), Set(frames.map(\.minX)).count == frames.count {
            return frames.indices.sorted { frames[$0].minX < frames[$1].minX }
        }
        if previous.isEmpty {
            return frames.indices.sorted { a, b in
                switch (storedPositions[a], storedPositions[b]) {
                case let (pa?, pb?) where pa != pb: return pa > pb
                case (nil, _?): return true
                case (_?, nil): return false
                default: return a > b
                }
            }
        }
        let known = previous.filter { $0 < frames.count }
        return frames.indices.filter { !known.contains($0) }.reversed() + known
    }

    /// Earlier versions re-added items under a new name each time they were arranged, which
    /// macOS treats as brand-new items and places at the far left, inside a menu bar hider's
    /// hidden section. Drops the settings macOS kept for all those old names.
    private static func forgetRenamedItems() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "statusItemGeneration") != nil else { return }
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("NSStatusItem") && (key.contains("BadgeBar.app.") || key.contains("BadgeBar.group.")) {
            defaults.removeObject(forKey: key)
        }
        defaults.removeObject(forKey: "statusItemGeneration")
    }

    private func makeItem(
        key: String,
        autosaveName: String,
        length: CGFloat = NSStatusItem.variableLength
    ) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: length)
        // macOS remembers each item's spot by this name, and reads it when the name is set.
        Self.restorePosition(of: autosaveName)
        item.autosaveName = autosaveName
        if let button = item.button {
            button.identifier = NSUserInterfaceItemIdentifier(key)
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
        }
        return item
    }

    private func tooltip(_ name: String, _ badge: Badge?) -> String {
        guard let badge else { return name }
        return badge.count == nil ? "\(name) — new activity" : "\(name) — \(badge.label)"
    }

    private func previewContent(for key: String, history: Bool = false) -> AnyView {
        guard let kind = kinds[key] else { return AnyView(EmptyView()) }
        let model = viewerModel(for: kind, history: history)
        let markRead: ([String]) -> Void = { [weak self] ids in
            guard let self else { return }
            self.store.markRead(ids, badges: self.monitor.badges)
        }
        return AnyView(NotificationViewer(model: model, store: store, markRead: markRead) { [weak self] in
            switch kind {
            case let .group(id): self?.openSettings(.group(id))
            case let .app(bundleID, _, true): self?.openSettings(.app(bundleID))
            default: self?.openSettings(nil)
            }
        })
    }

    /// History includes messages already marked as read and reaches further back.
    /// History comes from BadgeBar's own copy, since Notification Center forgets messages
    /// once they're cleared or withdrawn.
    private func viewerModel(for kind: Kind, history: Bool = false) -> ViewerModel {
        let limit = history ? 200 : 60
        if history { NotificationHistory.shared.sync() }
        func load(_ bundleIDs: [String]?, limit: Int) -> [DeliveredNotification] {
            if Demo.isOn { return Demo.notes(for: bundleIDs) }
            return history
                ? Array(NotificationHistory.shared.notes(for: bundleIDs).prefix(limit))
                : NotificationDatabase.recent(for: bundleIDs, limit: limit)
        }
        let badges = monitor.badges
        let canRead = Demo.isOn || Permissions.hasFullDiskAccess
        let showContent = store.general.showMessageContent
        let fetch = canRead && showContent
        let missing = fetch && !Demo.isOn && NotificationDatabase.isMissing

        func apps(_ list: [(bundleID: String, name: String)], notes: [DeliveredNotification]) -> [AppNotifications] {
            list.map { app in
                AppNotifications(
                    bundleID: app.bundleID,
                    name: app.name,
                    badge: badges[app.bundleID],
                    isRunning: AppIcons.isRunning(app.bundleID),
                    notifications: notes.filter { $0.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame }
                )
            }
        }

        switch kind {
        case let .app(bundleID, name, _):
            let notes = fetch ? load([bundleID], limit: limit) : []
            return ViewerModel(
                scope: .app(bundleID: bundleID),
                title: name,
                apps: apps([(bundleID, name)], notes: notes),
                canReadNotifications: canRead,
                showsContent: showContent,
                recent: fetch && !history ? recentHistory(for: bundleID) : [],
                includesRead: history,
                databaseMissing: missing
            )

        case let .group(id):
            let group = store.groups.first { $0.id == id }
            let members = group.map(store.members(of:)) ?? []
            let notes = fetch ? load(members.map(\.bundleID), limit: limit) : []
            let list = apps(members.map { ($0.bundleID, $0.name) }, notes: notes)
            return ViewerModel(
                scope: .group(symbol: group?.symbol ?? "tray.full"),
                title: group?.name ?? "Group",
                apps: sortByActivity(list),
                canReadNotifications: canRead,
                showsContent: showContent,
                includesRead: history,
                databaseMissing: missing
            )

        case .main:
            // Every app with a badge or recent notifications, newest activity first.
            let notes = fetch ? load(nil, limit: history ? 1000 : 120) : []
            var seen = Set<String>()
            var list: [(bundleID: String, name: String)] = []
            for entry in monitor.entries where entry.badge != nil && seen.insert(entry.bundleID.lowercased()).inserted {
                list.append((entry.bundleID, entry.name))
            }
            if Demo.isOn {
                for app in Demo.apps where app.badge != nil && seen.insert(app.bundleID.lowercased()).inserted {
                    list.append((app.bundleID, app.name))
                }
            }
            for note in notes where seen.insert(note.bundleID.lowercased()).inserted {
                list.append((resolveBundleID(note.bundleID), displayName(note.bundleID)))
            }
            return ViewerModel(
                scope: .all,
                title: "Notifications",
                apps: sortByActivity(apps(list, notes: notes)),
                canReadNotifications: canRead,
                showsContent: showContent,
                includesRead: history,
                databaseMissing: missing
            )
        }
    }

    private func sortByActivity(_ apps: [AppNotifications]) -> [AppNotifications] {
        apps.sorted { a, b in
            let da = a.notifications.first(where: store.isVisible)?.date ?? .distantPast
            let db = b.notifications.first(where: store.isVisible)?.date ?? .distantPast
            if da != db { return da > db }
            return (a.badge != nil ? 0 : 1) < (b.badge != nil ? 0 : 1)
        }
    }

    /// Notification Center often stores bundle IDs lowercased; prefer the real spelling.
    private func resolveBundleID(_ id: String) -> String {
        if let entry = monitor.entries.first(where: { $0.bundleID.caseInsensitiveCompare(id) == .orderedSame }) {
            return entry.bundleID
        }
        if let url = AppIcons.url(for: id), let real = Bundle(url: url)?.bundleIdentifier { return real }
        return id
    }

    private func displayName(_ id: String) -> String {
        if let entry = monitor.entries.first(where: { $0.bundleID.caseInsensitiveCompare(id) == .orderedSame }) {
            return entry.name
        }
        if let url = AppIcons.url(for: id) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return id
    }

    /// Demo mode: opens the first group's popover, for screenshots.
    func showDemoGroup() {
        guard let key = kinds.first(where: { if case .group = $0.value { true } else { false } })?.key,
              let button = items[key]?.button else { return }
        preview.toggle(key: key, button: button, content: previewContent(for: key))
    }

    // MARK: - Clicks

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        guard let key = sender.identifier?.rawValue else { return }
        guard let kind = kinds[key] else { return }
        let secondary = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if secondary { preview.close() }
        menuSource = sender
        menuClick = NSEvent.mouseLocation

        switch (kind, secondary) {
        case (.main, false) where monitor.isTrusted:
            preview.toggle(key: key, button: sender, click: menuClick, content: previewContent(for: key))
        case (.main, _):
            preview.close()
            show(mainMenu(), from: sender)
        case let (.app(bundleID, _, _), false):
            // Like a Dock icon: a click opens the app, and another click hides it again.
            // Messages are a right-click away.
            preview.close()
            AppIcons.toggle(bundleID, hidesWhenActive: store.general.clickToHide)
        case let (.app(bundleID, name, tracked), true):
            show(appMenu(key: key, bundleID: bundleID, name: name, tracked: tracked), from: sender)
        case (.group, false):
            // A group has no single app to open, so a click shows its messages.
            preview.toggle(key: key, button: sender, click: menuClick, content: previewContent(for: key))
        case let (.group(id), true):
            show(groupMenu(key: key, id: id), from: sender)
        }
    }

    /// Shows a menu the way macOS does for status items: attached below the icon, with the
    /// icon highlighted while it's open.
    private func show(_ menu: NSMenu, from button: NSStatusBarButton) {
        guard let key = button.identifier?.rawValue, let item = items[key] else { return }
        item.menu = menu
        button.performClick(nil)  // Tracks the menu until it closes.
        item.menu = nil  // Restore click actions for the next click.
        if !autoUnplaced.isEmpty { rebuild() }
    }

    // MARK: - Menus

    private func mainMenu() -> NSMenu {
        let menu = NSMenu()
        if monitor.needsRelaunch {
            menu.addItem(ClosureMenuItem("Restart BadgeBar to Finish Setup") { Permissions.relaunch() })
            menu.addItem(.separator())
        } else if !monitor.isTrusted {
            let setup = ClosureMenuItem("Finish Setting Up BadgeBar…") { [openGuide] in openGuide() }
            setup.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            menu.addItem(setup)
            menu.addItem(.separator())
        }

        let badges = store.visibleBadges(monitor.badges)
        let badged = monitor.entries.filter { badges[$0.bundleID] != nil }
        menu.addItem(.sectionHeader(title: "Notifications"))
        if badged.isEmpty {
            let empty = NSMenuItem(title: monitor.isTrusted ? "You're all caught up" : "Waiting for permission", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for entry in badged {
                menu.addItem(appItem(bundleID: entry.bundleID, name: entry.name, badge: badges[entry.bundleID]))
            }
            menu.addItem(ClosureMenuItem("Mark All as Read") { [store, monitor] in
                store.markRead(badged.map(\.bundleID), badges: monitor.badges)
            })
        }

        menu.addItem(.separator())
        menu.addItem(historyItem("Notification History…", key: "main"))
        menu.addItem(ClosureMenuItem("Settings…", key: ",") { [openSettings] in openSettings(nil) })
        menu.addItem(ClosureMenuItem("Welcome Guide") { [openGuide] in openGuide() })
        menu.addItem(ClosureMenuItem("Check for Updates…") { [checkForUpdates] in checkForUpdates() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Quit BadgeBar", key: "q") { NSApp.terminate(nil) })
        return menu
    }

    /// Right-click menu for an app: its messages first, then actions.
    private func appMenu(
        key: String,
        bundleID: String,
        name: String,
        tracked: Bool
    ) -> NSMenu {
        let menu = NSMenu()
        let badge = store.visibleBadge(for: bundleID, monitor.badges[bundleID])
        // The header is the app itself, with its unread count, and opens it.
        menu.addItem(appItem(bundleID: bundleID, name: name, badge: badge))
        menu.addItem(.separator())

        let notes = recentNotes(for: [bundleID])
        addNotificationItems(notes, bundleID: bundleID, name: name, badge: badge, limit: Self.menuMessageLimit, to: menu)
        menu.addItem(historyItem("Notification History…", key: key))

        menu.addItem(.separator())
        if badge != nil || !notes.isEmpty {
            menu.addItem(ClosureMenuItem("Mark as Read", symbol: "checkmark.circle") { [store, monitor] in
                store.markRead([bundleID], badges: monitor.badges)
            })
        }
        if tracked {
            menu.addItem(ClosureMenuItem("Customize…", symbol: "slider.horizontal.3") { [openSettings] in
                openSettings(.app(bundleID))
            })
            menu.addItem(ClosureMenuItem("Remove from Menu Bar", symbol: "minus.circle") { [store] in
                store.removeApp(bundleID)
            })
        } else {
            menu.addItem(ClosureMenuItem("Keep in Menu Bar", symbol: "pin") { [store] in
                store.track(bundleID: bundleID, name: name)
            })
        }
        addBadgeBarItems(to: menu, apps: [(bundleID, name)])
        return menu
    }

    /// Commands at the bottom of every icon's menu: BadgeBar's own, then Quit for the icon's
    /// running apps (Quit All for a group). BadgeBar itself quits from the main menu.
    private func addBadgeBarItems(to menu: NSMenu, apps: [(bundleID: String, name: String)]) {
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Settings…", key: ",", symbol: "gearshape") { [openSettings] in openSettings(nil) })

        let running = apps.compactMap { app in
            NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first.map { (app.name, $0) }
        }
        guard !running.isEmpty else { return }
        menu.addItem(.separator())
        let title = running.count == 1 ? "Quit \(running[0].0)" : "Quit All"
        menu.addItem(ClosureMenuItem(title, symbol: "power") {
            running.forEach { $0.1.terminate() }
        })
    }

    private func groupMenu(key: String, id: UUID) -> NSMenu {
        let menu = NSMenu()
        guard let group = store.groups.first(where: { $0.id == id }) else { return menu }
        let badges = store.visibleBadges(monitor.badges)
        let members = store.members(of: group)
        let notes = recentNotes(for: members.map(\.bundleID))

        for app in members {
            let badge = badges[app.bundleID]
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            menu.addItem(appItem(bundleID: app.bundleID, name: app.name, badge: badge))
            let appNotes = notes.filter { $0.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame }
            addNotificationItems(appNotes, bundleID: app.bundleID, name: app.name, badge: badge, limit: 3, to: menu)
        }
        menu.addItem(.separator())
        menu.addItem(historyItem("Notification History…", key: key))
        menu.addItem(.separator())
        if !badges.filter({ id in members.contains { $0.bundleID == id.key } }).isEmpty || !notes.isEmpty {
            menu.addItem(ClosureMenuItem("Mark All as Read", symbol: "checkmark.circle") { [store, monitor] in
                store.markRead(members.map(\.bundleID), badges: monitor.badges)
            })
        }
        menu.addItem(ClosureMenuItem("Customize Group…", symbol: "slider.horizontal.3") { [openSettings] in openSettings(.group(id)) })
        addBadgeBarItems(to: menu, apps: members.map { ($0.bundleID, $0.name) })
        return menu
    }

    private static let menuMessageLimit = 6

    /// Recent, not-cleared notifications, or none if previews are off or not permitted.
    private func recentNotes(for bundleIDs: [String]) -> [DeliveredNotification] {
        guard store.general.showMessageContent, Permissions.hasFullDiskAccess else { return [] }
        return NotificationDatabase.recent(for: bundleIDs, limit: 60).filter(store.isVisible)
    }

    /// Adds one menu item per message (sender as the title, message as the subtitle). The rest
    /// are a click away in Notification History, listed right below.
    private func addNotificationItems(
        _ notes: [DeliveredNotification],
        bundleID: String,
        name: String,
        badge: Badge?,
        limit: Int,
        to menu: NSMenu
    ) {
        guard store.general.showMessageContent else { return }
        guard Permissions.hasFullDiskAccess else {
            menu.addItem(ClosureMenuItem("Allow Full Disk Access to See Messages…") {
                Permissions.requestFullDiskAccess()
            })
            return
        }
        if NotificationDatabase.isMissing {
            let note = NSMenuItem(title: "Messages Can't Be Read Right Now", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            menu.addItem(ClosureMenuItem("Restart Notification Center") { NotificationDatabase.restartService() })
            addRecentItems(bundleID: bundleID, limit: min(limit, Self.recentLimit), to: menu)
            return
        }
        if notes.isEmpty {
            let empty = NSMenuItem(title: badge == nil ? "No new messages" : "Open \(name) to read new messages", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            addRecentItems(bundleID: bundleID, limit: min(limit, Self.recentLimit), to: menu)
            return
        }

        let unread = badge?.count ?? 0
        for (index, note) in notes.prefix(limit).enumerated() {
            menu.addItem(messageItem(note, bundleID: bundleID, unread: index < unread))
        }
    }

    private static let recentLimit = 3

    /// With nothing new, the last few messages from BadgeBar's history, dimmed, so the menu
    /// isn't empty after the app (or the user) cleared them from Notification Center.
    private func addRecentItems(bundleID: String, limit: Int, to menu: NSMenu) {
        let recent = recentHistory(for: bundleID)
        guard !recent.isEmpty else { return }
        menu.addItem(.sectionHeader(title: "Recent"))
        for note in recent.prefix(limit) {
            menu.addItem(NotificationMenuItem(note, icon: AppIcons.icon(for: bundleID), unread: false, dimmed: true) {
                AppIcons.open(bundleID)
            })
        }
    }

    /// Saved messages for an app, minus ones the user dismissed.
    private func recentHistory(for bundleID: String) -> [DeliveredNotification] {
        NotificationHistory.shared.notes(for: [bundleID]).filter { !store.cleared.ids.contains($0.id) }
    }

    /// Opens the notification preview under the menu's icon, including messages already read.
    private func historyItem(_ title: String, key: String, symbol: String = "clock.arrow.circlepath") -> NSMenuItem {
        ClosureMenuItem(title, symbol: symbol) { [weak self] in
            guard let self, let button = self.menuSource else { return }
            self.preview.toggle(
                key: key,
                button: button,
                click: self.menuClick,
                content: self.previewContent(for: key, history: true)
            )
        }
    }

    private func messageItem(_ note: DeliveredNotification, bundleID: String, unread: Bool) -> NSMenuItem {
        NotificationMenuItem(note, icon: AppIcons.icon(for: bundleID), unread: unread) { AppIcons.open(bundleID) }
    }

    private func appItem(bundleID: String, name: String, badge: Badge?) -> NSMenuItem {
        let item = ClosureMenuItem(name) { AppIcons.open(bundleID) }
        let icon = AppIcons.icon(for: bundleID).copy() as! NSImage
        icon.size = NSSize(width: 16, height: 16)
        item.image = icon
        if let badge {
            item.badge = badge.count.map { NSMenuItemBadge(count: $0) } ?? NSMenuItemBadge(string: "•")
        }
        return item
    }
}

/// NSMenuItem that runs a closure when chosen.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", symbol: String? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}
