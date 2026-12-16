import SwiftUI

/// Standard top-right navigation bar Notification Bell with live unread count badge.
public struct NotificationBellButton: View {
    public let unreadCount: Int
    public let action: () -> Void

    @Environment(\.designTheme) private var theme

    public init(unreadCount: Int, action: @escaping () -> Void) {
        self.unreadCount = unreadCount
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: unreadCount > 0 ? "bell.badge.fill" : "bell")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(unreadCount > 0 ? theme.accent : theme.textPrimary)

                if unreadCount > 0 {
                    Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                        .font(DesignTokens.Typography.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(theme.onStatusFill)
                        .padding(.horizontal, DesignTokens.Spacing.xxs)
                        .padding(.vertical, 1)
                        .background(theme.negative, in: Capsule())
                        .offset(x: 8, y: -6)
                        .accessibilityHidden(true)
                }
            }
            .minimumHitTarget()
        }
        .accessibilityLabel(unreadCount > 0 ? "Notifications, \(unreadCount) unread" : "Notifications")
        .accessibilityHint("Opens notification inbox")
    }
}

#Preview {
    NavigationStack {
        Text("Preview")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NotificationBellButton(unreadCount: 4) {}
                }
            }
    }
    .environment(\.designTheme, .resolve(colorScheme: .dark))
}
