import AppKit
import Combine
import Darwin
import SwiftUI
import Sparkle

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = Demo.isOn ? Store(defaults: Demo.defaults) : Store()
    private let monitor = BadgeMonitor()
    private let router = SettingsRouter()
    private var statusBar: StatusBarController?
    private var export: BadgeExport?
    /// Links that arrive while BadgeBar is still starting up, handled once it's ready.
    private var pendingLinks: [URL]? = []
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private let starPrompt = StarPrompt()
    private var cancellables: Set<AnyCancellable> = []
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        if Demo.isOn {
            Demo.seed(store)
            if let text = Demo.showsText { store.general.showMessageContent = text }
        }

        // The bundle icon follows the system's icon style by itself; the App Icon setting can
        // pin the Dock and ⌘-Tab to the light or dark version instead.
        store.$general
            .map(\.appIcon)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateAppIcon() }
            .store(in: &cancellables)

        monitor.start(interval: store.general.pollInterval)
        store.$general
            .map(\.pollInterval)
            .removeDuplicates()
            .dropFirst()
            .sink { [monitor] in monitor.setInterval($0) }
            .store(in: &cancellables)

        let history = NotificationHistory.shared
        store.$general
            .map { ($0.historyLimit, $0.showMessageContent) }
            .removeDuplicates { $0 == $1 }
            .sink { limit, enabled in
                history.limit = limit
                history.isEnabled = enabled
            }
            .store(in: &cancellables)
        history.start()

        statusBar = StatusBarController(
            store: store,
            monitor: monitor,
            openSettings: { [weak self] in self?.showSettings(selecting: $0) },
            openGuide: { [weak self] in self?.showOnboarding() },
            checkForUpdates: { [weak self] in self?.updater.checkForUpdates(nil) }
        )
        export = BadgeExport(store: store, monitor: monitor)
        if Demo.opensGroup {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.statusBar?.showDemoGroup() }
        }

        // macOS sometimes applies a fresh Accessibility grant only after a relaunch.
        // Do that for the user instead of asking them to quit and reopen.
        monitor.$needsRelaunch
            .removeDuplicates()
            .filter { $0 }
            .delay(for: .seconds(1.2), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                let onboarding = self?.onboardingWindow?.isVisible == true
                Permissions.relaunch(resumingAt: onboarding ? .apps : nil)
            }
            .store(in: &cancellables)

        let defaults = UserDefaults.standard
        if let raw = defaults.object(forKey: Permissions.resumeStepKey) as? Int,
           let step = OnboardingStep(rawValue: raw) {
            defaults.removeObject(forKey: Permissions.resumeStepKey)
            showOnboarding(at: step)
        } else if !store.general.hasCompletedOnboarding {
            showOnboarding()
        } else if !monitor.isTrusted {
            showOnboarding(at: .accessibility)
        }

        // After the welcome guide is up, so a link can't push it out of the way.
        if let links = pendingLinks {
            pendingLinks = nil
            if !links.isEmpty { application(NSApp, open: links) }
        }
    }

    private func updateAppIcon() {
        let name: String? = switch store.general.appIcon {
        case .automatic: nil
        case .light: "AppIcon-light"
        case .dark: "AppIcon-dark"
        }
        NSApp.applicationIconImage = name
            .flatMap { Bundle.main.url(forResource: $0, withExtension: "png") }
            .flatMap(NSImage.init(contentsOf:))
    }

    /// Launching the app again (e.g. from Finder or Spotlight) while it's running opens settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showSettings() }
        return true
    }

    /// `badgebar://` links from other apps, e.g. Raycast or a Stream Deck button.
    func application(_ application: NSApplication, open urls: [URL]) {
        // A link that launches BadgeBar can arrive before the Dock has been read.
        if pendingLinks != nil {
            pendingLinks? += urls
            return
        }
        // Opening a link activates BadgeBar. Unless a link opened an app or Settings, step back
        // so BadgeBar's menus and windows don't take over. Deactivating, rather than hiding,
        // leaves any BadgeBar window where it was.
        var keepFocus = false
        for url in urls {
            switch URLCommand(url) {
            case let .open(bundleID):
                // Only apps BadgeBar shows, as clicking its icons would.
                let known = store.apps.map(\.bundleID) + monitor.entries.map(\.bundleID)
                if let id = known.first(where: { $0.lowercased() == bundleID.lowercased() }) {
                    keepFocus = AppIcons.open(id) || keepFocus
                }
            case let .markRead(bundleID):
                let badges = monitor.badges
                let ids = bundleID.map { id in
                    // Links may not match the bundle ID's letter case; badges are keyed by it.
                    [badges.keys.first { $0.lowercased() == id.lowercased() } ?? id]
                } ?? Array(badges.keys)
                store.markRead(ids, badges: badges)
            case .settings:
                showSettings()
                keepFocus = true
            case nil:
                break
            }
        }
        let guideOpen = onboardingWindow?.isVisible == true
        if !keepFocus, !guideOpen, NSApp.isActive { NSApp.deactivate() }
    }

    /// Other tools shouldn't keep reading counts that are no longer kept up to date.
    func applicationWillTerminate(_ notification: Notification) {
        export?.stop()
    }

    // MARK: - Windows

    func showSettings(selecting item: SidebarItem? = nil) {
        if let item { router.selection = item }
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: SettingsView(
                store: store,
                monitor: monitor,
                router: router,
                openGuide: { [weak self] in self?.showOnboarding() }
            ))
            hosting.sceneBridgingOptions = [.title, .toolbars]

            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            // A toolbar gives the window the tall, modern title bar that the sidebar runs up
            // into, as in System Settings. Without one it gets a thin, old-style title bar.
            window.toolbar = NSToolbar(identifier: "BadgeBarSettings")
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
            window.title = "BadgeBar"
            window.setContentSize(NSSize(width: 820, height: 600))
            window.setFrameAutosaveName("BadgeBarSettings")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        present(settingsWindow)
    }

    func showOnboarding(at step: OnboardingStep = .welcome) {
        onboardingWindow?.close()
        // Read now: completing onboarding sets this before the closure runs. Anyone who has
        // already finished onboarding, including people updating, never gets the star prompt.
        let isFirstCompletion = !store.general.hasCompletedOnboarding
        let view = OnboardingView(store: store, monitor: monitor, step: step) { [weak self] openSettings in
            let screen = self?.onboardingWindow?.screen
            self?.onboardingWindow?.close()
            if openSettings { self?.showSettings(selecting: .menuBar) }
            if isFirstCompletion { self?.starPrompt.show(on: screen) }
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        onboardingWindow = window
        present(window)
    }

    /// While a window is open BadgeBar behaves like a regular app (Dock icon, ⌘-Tab), then
    /// steps back to being menu-bar-only when the last window closes.
    private func present(_ window: NSWindow?) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        if closing === settingsWindow { ColorPanelSession.shared.end() }
        let others = [settingsWindow, onboardingWindow].compactMap { $0 }.filter { $0 !== closing && $0.isVisible }
        if others.isEmpty {
            DispatchQueue.main.async { [weak self] in
                // Checked now because closing onboarding can open Settings straight after.
                guard let self, self.settingsWindow?.isVisible != true, self.onboardingWindow?.isVisible != true else { return }
                NSApp.setActivationPolicy(.accessory)
            }
        }
        // Release closed windows and their view trees; BadgeBar mostly lives in the menu bar,
        // so there's no point holding on to them. The router keeps the selected page.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if closing === self.settingsWindow { self.settingsWindow = nil }
            if closing === self.onboardingWindow { self.onboardingWindow = nil }
        }
        guard others.isEmpty else { return }
        // Once the window's views are gone, drop the icons its lists loaded and hand freed
        // memory back to macOS now rather than whenever it gets around to reclaiming it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            AppIcons.releaseLargeIcons()
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    // MARK: - Main menu

    /// A standard menu so ⌘C/⌘V, ⌘W, ⌘Q and friends work in BadgeBar's windows.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About BadgeBar", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(ClosureMenuItem("Settings…", key: ",") { [weak self] in self?.showSettings() })
        appMenu.addItem(ClosureMenuItem("Welcome Guide") { [weak self] in self?.showOnboarding() })
        appMenu.addItem(ClosureMenuItem("Check for Updates…") { [weak self] in self?.updater.checkForUpdates(nil) })
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide BadgeBar", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit BadgeBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu: appMenu, title: "BadgeBar")

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu: edit, title: "Edit")

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(submenu: window, title: "Window")
        NSApp.windowsMenu = window

        return main
    }
}

private extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        submenu.title = title
        item.submenu = submenu
        addItem(item)
    }
}
