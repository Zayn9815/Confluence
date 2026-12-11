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
                Image(systemName: unreadCount > 0 ? "bell.fill" : "bell")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .liquidGlassControl(.regular, in: Circle(), interactive: true)

                if unreadCount > 0 {
                    Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(theme.negative, in: Capsule())
                        .offset(x: 4, y: -4)
                }
            }
            .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(unreadCount > 0 ? "Notifications, \(unreadCount) unread" : "Notifications")
    }
}
