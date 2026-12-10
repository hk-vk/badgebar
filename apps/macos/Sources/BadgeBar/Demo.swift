import Foundation

/// Demo mode: fake unread counts and messages for trying out the menu bar and its popovers.
/// It uses its own settings, so the real setup is left alone. Start it with
/// `open BadgeBar.app --args -BadgeBarDemo YES`; a normal launch is unaffected.
enum Demo {
    static let isOn = UserDefaults.standard.bool(forKey: "BadgeBarDemo")

    /// For screenshots: `-BadgeBarDemoOpen YES` opens the first group's popover at launch,
    /// `-BadgeBarDemoText YES|NO` sets message text, and `-BadgeBarDemoExpand <bundle ID>`
    /// expands that app's messages.
    static let opensGroup = isOn && UserDefaults.standard.bool(forKey: "BadgeBarDemoOpen")
    static let showsText: Bool? = isOn && UserDefaults.standard.object(forKey: "BadgeBarDemoText") != nil
        ? UserDefaults.standard.bool(forKey: "BadgeBarDemoText") : nil
    static let expanded = isOn ? UserDefaults.standard.string(forKey: "BadgeBarDemoExpand") : nil

    /// Demo settings, kept apart from the real ones.
    static var defaults: UserDefaults {
        UserDefaults(suiteName: "io.github.hk-vk.badgebar.demo") ?? .standard
    }

    struct App {
        let bundleID: String
        let name: String
        let badge: Badge?
        let grouped: Bool
        /// Sender, message and minutes ago, newest first.
        let messages: [(String, String, Double)]
    }

    static let apps: [App] = [
        App(bundleID: "ru.keepcoder.Telegram", name: "Telegram", badge: Badge(label: "3"), grouped: true, messages: [
            ("Alex", "Are you coming for dinner tonight?", 2),
            ("Sam", "sent a photo", 14),
            ("Alex", "Call me when you're free", 62),
        ]),
        App(bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp", badge: Badge(label: "5"), grouped: true, messages: [
            ("Project Team", "Jordan: pushed the fix, can you check?", 5),
            ("Taylor", "ok 👍", 20),
        ]),
        // A badge with nothing to preview, like the imo case in issue #11.
        App(bundleID: "com.apple.MobileSMS", name: "Messages", badge: Badge(label: "1"), grouped: true, messages: []),
        App(bundleID: "com.tinyspeck.slackmacgap", name: "Slack", badge: Badge(label: "2"), grouped: false, messages: [
            ("#design", "Riley: new mocks are up", 8),
        ]),
    ]

    static var badges: [String: Badge] {
        var result: [String: Badge] = [:]
        for app in apps { result[app.bundleID] = app.badge }
        return result
    }

    private static let launched = Date()

    /// Demo messages for these apps (all apps when nil), newest first.
    static func notes(for bundleIDs: [String]?) -> [DeliveredNotification] {
        var id: Int64 = -1
        var notes: [DeliveredNotification] = []
        for app in apps {
            for (sender, body, minutes) in app.messages {
                id -= 1
                guard bundleIDs?.contains(app.bundleID) ?? true else { continue }
                notes.append(DeliveredNotification(
                    id: id, bundleID: app.bundleID, title: sender, subtitle: "", body: body,
                    date: launched.addingTimeInterval(-minutes * 60)
                ))
            }
        }
        return notes.sorted { $0.date > $1.date }
    }

    /// Fills an empty demo setup: a Chats group, Slack on its own and BadgeBar's own icon.
    @MainActor
    static func seed(_ store: Store) {
        guard store.apps.isEmpty else { return }
        let group = AppGroup(name: "Chats", symbol: "bubble.left.and.bubble.right.fill")
        store.groups = [group]
        store.apps = apps.map { TrackedApp(bundleID: $0.bundleID, name: $0.name, groupID: $0.grouped ? group.id : nil) }
        store.general.hasCompletedOnboarding = true
        store.general.showMainIcon = true
    }
}
