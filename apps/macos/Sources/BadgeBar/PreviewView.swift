import SwiftUI

/// One app's notifications in the viewer.
struct AppNotifications: Identifiable {
    var id: String { bundleID }
    let bundleID: String
    let name: String
    let badge: Badge?
    let isRunning: Bool
    let notifications: [DeliveredNotification]
}

struct ViewerModel {
    enum Scope {
        case app(bundleID: String)
        case group(symbol: String)
        case all
    }

    let scope: Scope
    let title: String
    let apps: [AppNotifications]
    let canReadNotifications: Bool
    let showsContent: Bool
    /// Saved messages to show, dimmed, when the app has nothing new.
    var recent: [DeliveredNotification] = []
    /// History: also lists notifications already marked as read.
    var includesRead = false
    /// Full Disk Access is granted but Notification Center's database file is missing.
    var databaseMissing = false
}

/// A Notification Center–style viewer used for hover previews, groups, and the all-apps list.
struct NotificationViewer: View {
    let model: ViewerModel
    @ObservedObject var store: Store
    var markRead: ([String]) -> Void
    var openSettings: () -> Void

    @Environment(\.closePreview) private var close
    @State private var expanded: Set<String> = []
    @State private var showAll = false

    private static let initialCount = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if model.showsContent && !model.canReadNotifications {
                FullDiskAccessCard()
            } else if model.showsContent && model.databaseMissing {
                MissingDatabaseCard()
            }

            content
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
        .tint(.brand)
        .focusEffectDisabled()
        .motionAware(.ui, value: expanded)
        .motionAware(.ui, value: showAll)
        .motionAware(.ui, value: store.cleared)
        .onAppear { if let id = Demo.expanded { expanded.insert(id) } }
    }

    private var showContent: Bool { model.canReadNotifications && model.showsContent }

    private func visible(_ app: AppNotifications) -> [DeliveredNotification] {
        guard showContent else { return [] }
        if model.includesRead { return app.notifications.filter { !store.cleared.ids.contains($0.id) } }
        return app.notifications.filter(store.isVisible)
    }

    /// The app's badge unless the user has marked it as read.
    private func badge(for app: AppNotifications) -> Badge? {
        store.visibleBadge(for: app.bundleID, app.badge)
    }

    private var totalBadge: Badge? {
        Badge.combine(model.apps.compactMap(badge(for:)))
    }

    private var hasUnread: Bool {
        model.apps.contains { !visible($0).isEmpty || badge(for: $0) != nil }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            switch model.scope {
            case let .app(bundleID):
                AppIconView(bundleID: bundleID, size: 30)
            case let .group(symbol):
                Image(systemName: symbol)
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .frame(width: 30, height: 30)
            case .all:
                EmptyView()
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(model.title)
                    .font(model.scope.isAll ? .title3.weight(.bold) : .headline)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if hasUnread {
                    Button {
                        markRead(model.apps.map(\.bundleID))
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .nativeButton(shape: .circle)
                    .help(model.scope.isAll ? "Mark All as Read" : "Mark as Read")
                    .accessibilityLabel(model.scope.isAll ? "Mark All as Read" : "Mark as Read")
                }

                if case let .app(bundleID) = model.scope {
                    Button("Open") { open(bundleID) }
                        .nativeButton(prominent: true)
                }
            }
            .controlSize(.small)
        }
    }

    private var summary: String {
        if case let .app(bundleID) = model.scope, !AppIcons.isRunning(bundleID) { return "Not running" }
        guard let badge = totalBadge else {
            return model.scope.isAll ? "You're all caught up" : "No new notifications"
        }
        guard let count = badge.count else { return "New activity" }
        return count == 1 ? "1 unread" : "\(count) unread"
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch model.scope {
        case .app:
            if let app = model.apps.first {
                let notes = visible(app)
                if notes.isEmpty {
                    let recent = showContent ? model.recent.filter { !store.cleared.ids.contains($0.id) } : []
                    EmptyState(text: showContent ? (recent.isEmpty ? "No recent notifications" : "No new notifications") : "Open the app to read new messages.")
                    if !recent.isEmpty {
                        Text("Recent")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                        VStack(spacing: 8) {
                            ForEach(recent.prefix(3)) { note in
                                card(note, app: app, unread: false, showIcon: false)
                            }
                        }
                        .opacity(0.6)
                    }
                } else {
                    let shown = showAll ? notes : Array(notes.prefix(Self.initialCount))
                    FittedScrollView(maxHeight: 480) {
                        VStack(spacing: 8) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { index, note in
                                card(note, app: app, unread: index < (badge(for: app)?.count ?? 0), showIcon: false)
                            }
                        }
                    }
                    if !showAll && notes.count > Self.initialCount {
                        Button("Show \(notes.count - Self.initialCount) More") { showAll = true }
                            .nativeButton()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else if let hidden = hiddenUnread(app, shown: shown.count) {
                        Button(hidden) { open(app.bundleID) }
                            .buttonStyle(.link)
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        case .group, .all:
            let apps = model.apps.filter { badge(for: $0) != nil || !visible($0).isEmpty || !model.scope.isAll }
            if apps.isEmpty {
                EmptyState(text: "No notifications", symbol: "bell.slash")
            } else {
                FittedScrollView(maxHeight: 480) {
                    VStack(spacing: 0) {
                        ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                            if index > 0 {
                                Rectangle().fill(Color.hairline.opacity(0.5)).frame(height: 0.5).padding(.leading, 46)
                            }
                            row(for: app)
                        }
                    }
                    .padding(.vertical, 3)
                    .contentCard(cornerRadius: 14)
                }
            }
        }
    }

    /// One line per app: its icon, name and count, and with message text on, its latest
    /// message. Clicking a line with messages expands them; otherwise it opens the app.
    @ViewBuilder
    private func row(for app: AppNotifications) -> some View {
        let notes = visible(app)
        let isExpanded = expanded.contains(app.bundleID) && !notes.isEmpty

        AppRow(
            app: app,
            latest: notes.first,
            badge: badge(for: app),
            showsChevron: showContent,
            canExpand: !notes.isEmpty,
            isExpanded: isExpanded,
            onTap: { notes.isEmpty ? open(app.bundleID) : toggle(app.bundleID) },
            onMarkRead: { markRead([app.bundleID]) }
        )

        if isExpanded {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(notes.prefix(8).enumerated()), id: \.element.id) { index, note in
                    card(note, app: app, unread: index < (badge(for: app)?.count ?? 0), showIcon: false)
                }
                Button("Open \(app.name)") { open(app.bundleID) }
                    .buttonStyle(.link)
                    .font(.caption)
                    .padding(.leading, 4)
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 10)
            .transition(.opacity)
        }
    }

    private func card(
        _ note: DeliveredNotification,
        app: AppNotifications,
        unread: Bool,
        showIcon: Bool,
        onTap: (() -> Void)? = nil
    ) -> some View {
        NotificationCard(
            note: note,
            bundleID: app.bundleID,
            isUnread: unread,
            onTap: onTap ?? { open(app.bundleID) },
            onDismiss: { store.dismiss(note) }
        )
    }

    /// When the badge counts more than the cards shown (Notification Center doesn't keep every
    /// message), say so, so the count and the list never disagree.
    private func hiddenUnread(_ app: AppNotifications, shown: Int) -> String? {
        let unread = badge(for: app)?.count ?? 0
        let extra = max(unread - shown, visible(app).count - shown, 0)
        guard extra > 0 else { return nil }
        return "\(extra) more unread — open \(app.name) to read \(extra == 1 ? "it" : "them")"
    }

    private func toggle(_ bundleID: String) {
        if expanded.contains(bundleID) { expanded.remove(bundleID) } else { expanded.insert(bundleID) }
    }

    private func open(_ bundleID: String) {
        close()
        AppIcons.open(bundleID)
    }
}

private extension ViewerModel.Scope {
    var isAll: Bool {
        if case .all = self { return true }
        return false
    }
}

// MARK: - Cards

/// A single notification, drawn like a macOS notification banner.
struct NotificationCard: View {
    let note: DeliveredNotification
    let bundleID: String
    let isUnread: Bool
    let onTap: () -> Void
    let onDismiss: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 10) {
                AppIconView(bundleID: bundleID, size: 32)
                    .overlay(alignment: .topLeading) {
                        if isUnread {
                            Circle()
                                .fill(Color.brand)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
                                .offset(x: -3, y: -2)
                        }
                    }

                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(note.title.isEmpty ? note.subtitle : note.title)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(Self.time(note.date))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    if !note.subtitle.isEmpty && !note.title.isEmpty {
                        Text(note.subtitle)
                            .font(.callout)
                            .lineLimit(1)
                    }
                    if !note.body.isEmpty {
                        Text(note.body)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardBackground(highlighted: hovering)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        // Like Notification Center: a close button appears on the corner while hovering.
        .overlay(alignment: .topLeading) {
            if hovering {
                ClearButton(action: onDismiss)
                    .offset(x: -6, y: -6)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .onHover { hovering = $0 }
        .animation(.feedback, value: hovering)
    }

    /// "now", "5m", "2h", then the time or date, as Notification Center shows it.
    static func time(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// A line in a group or the all-apps list. On hover the count turns into a button that marks
/// the app as read.
private struct AppRow: View {
    let app: AppNotifications
    let latest: DeliveredNotification?
    let badge: Badge?
    /// Message text is on, so lines keep room for the chevron and the counts line up.
    let showsChevron: Bool
    let canExpand: Bool
    let isExpanded: Bool
    let onTap: () -> Void
    let onMarkRead: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                AppIconView(bundleID: app.bundleID, size: 26)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(app.name)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        if let latest {
                            Text(NotificationCard.time(latest.date))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                    if let latest {
                        snippet(latest)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if showsChevron && !app.isRunning {
                        Text("Not running")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                ZStack(alignment: .trailing) {
                    if hovering && (badge != nil || latest != nil) {
                        ClearButton(action: onMarkRead)
                            .help("Mark \(app.name) as read")
                    } else if let badge {
                        CountPill(badge: badge)
                    }
                }
                .frame(minWidth: 22, alignment: .trailing)

                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 8)
                        .opacity(canExpand ? 1 : 0)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.05 : 0))
                    .padding(.horizontal, 3)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.feedback, value: hovering)
        .help(canExpand ? (isExpanded ? "Hide messages" : "Show messages") : "Open \(app.name)")
        // The ✕ only appears on hover, so keyboard and VoiceOver users get it as an action.
        .accessibilityAction(named: "Mark \(app.name) as Read") {
            if badge != nil || latest != nil { onMarkRead() }
        }
    }

    /// "Sender: message", with the sender in bold.
    private func snippet(_ note: DeliveredNotification) -> Text {
        let sender = note.title.isEmpty ? note.subtitle : note.title
        let message = note.body.isEmpty ? (note.title.isEmpty ? "" : note.subtitle) : note.body
        if sender.isEmpty { return Text(message) }
        if message.isEmpty { return Text(sender) }
        return Text(sender).fontWeight(.semibold) + Text(" \(message)")
    }
}

private struct ClearButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(Circle().fill(.regularMaterial))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .help("Clear")
        .accessibilityLabel("Clear")
    }
}

private extension View {
    /// Notification cards are opaque so stacked cards don't show through each other.
    func cardBackground(highlighted: Bool = false) -> some View {
        background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.primary.opacity(highlighted ? 0.04 : 0))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.hairline.opacity(0.6), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.05), radius: 1.5, y: 1)
        )
    }
}

/// A scroll view that is only as tall as its content, up to a maximum.
private struct FittedScrollView<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder var content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { contentHeight = $0 }
        }
        .scrollIndicators(.automatic)
        .frame(height: min(max(contentHeight, 1), maxHeight))
        .padding(.horizontal, -6)
    }
}

// MARK: - Supporting views

private struct FullDiskAccessCard: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "text.bubble.fill")
                .font(.title3)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 6) {
                Text("See your messages here").font(.subheadline.weight(.semibold))
                Text("Allow Full Disk Access to preview notifications. They're read on your Mac and never leave it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Allow in System Settings…") { Permissions.openFullDiskAccessSettings() }
                    .nativeButton()
                    .controlSize(.small)
            }
        }
        .padding(12)
        .contentCard()
    }
}

private struct MissingDatabaseCard: View {
    @State private var restarted = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.bubble.fill")
                .font(.title3)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 6) {
                Text("Messages can't be read right now").font(.subheadline.weight(.semibold))
                Text(restarted
                     ? "Restarted. New notifications will show here as they arrive."
                     : "macOS lost its notification history. Restarting Notification Center fixes it. Notifications already received can't be recovered.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !restarted {
                    Button("Restart Notification Center") {
                        NotificationDatabase.restartService()
                        restarted = true
                    }
                    .nativeButton()
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .contentCard()
    }
}

private struct EmptyState: View {
    let text: String
    var symbol: String?

    var body: some View {
        VStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(.tertiary)
            }
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, symbol == nil ? 6 : 18)
    }
}

struct CountPill: View {
    let badge: Badge
    var color: Color = .red

    var body: some View {
        Text(badge.count == nil ? "•" : BadgeRenderer.displayLabel(badge))
            .font(.caption2.weight(.bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 16, minHeight: 16)
            .background(Capsule().fill(badge.count == nil ? Color.secondary : color))
            .contentTransition(.numericText())
    }
}
