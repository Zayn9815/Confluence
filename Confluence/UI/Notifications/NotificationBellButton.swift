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
            Image(systemName: unreadCount > 0 ? "bell.fill" : "bell")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.16),
                                    Color(hex: ObsidianSapphireHex.sapphireAccent, opacity: 0.14),
                                    Color(hex: ObsidianSapphireHex.cardBottom, opacity: 0.34)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .liquidGlassControl(.regular, in: Circle(), interactive: true)
                .clipShape(Circle())
                .overlay(alignment: .topTrailing) {
                    if unreadCount > 0 {
                        Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(theme.negative)
                                    .shadow(color: theme.negative.opacity(0.65), radius: 5, x: 0, y: 1)
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.white.opacity(0.45), lineWidth: 0.75)
                            )
                            .offset(x: 4, y: -4)
                            .zIndex(10)
                            .allowsHitTesting(false)
                    }
                }
                .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .zIndex(10)
        .accessibilityLabel(unreadCount > 0 ? "Notifications, \(unreadCount) unread" : "Notifications")
    }
}
