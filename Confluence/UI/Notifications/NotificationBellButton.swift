import SwiftUI

/// Standard top-right navigation bar Notification Bell with live unread count badge.
public struct NotificationBellButton: View {
    public let unreadCount: Int
    public let palette: ConfluencePalette
    public let action: () -> Void

    @Environment(\.designTheme) private var theme

    public init(unreadCount: Int, palette: ConfluencePalette, action: @escaping () -> Void) {
        self.unreadCount = unreadCount
        self.palette = palette
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: unreadCount > 0 ? "bell.badge.fill" : "bell")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(unreadCount > 0 ? theme.accent : theme.textPrimary)
                    .frame(width: 30, height: 30)

                if unreadCount > 0 {
                    Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(theme.onStatusFill)
                        .padding(.horizontal, DesignTokens.Spacing.xxs)
                        .padding(.vertical, 1)
                        .background(theme.negative, in: Capsule())
                        .offset(x: 5, y: -2)
                }
            }
            .minimumHitTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(unreadCount > 0 ? "Notifications, \(unreadCount) unread" : "Notifications")
    }
}
