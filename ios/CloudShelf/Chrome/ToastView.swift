import SwiftUI

/// The transient message above the bar, where Android shows a snackbar. The text comes from
/// `ShelfMessages.shared`, which every screen writes to.
struct ToastView: View {
    var text: String
    @Environment(\.appColors) private var colors

    var body: some View {
        Text(text).shelfText(.bodyMedium)
            .foregroundStyle(colors.inverseOnSurface)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: 520, alignment: .leading)
            .background(colors.inverseSurface, in: RoundedRectangle(cornerRadius: 4))
            .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
            .padding(.horizontal, 12).padding(.bottom, 12)
            .accessibilityIdentifier("toast")
            .accessibilityAddTraits(.isStaticText)
    }
}
