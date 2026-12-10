import SwiftUI

/// A checkmark while the account is enabled, a bar while it is off.
struct MusicAccountCardSwitchMark: View {
    let isOn: Bool
    var size: CGFloat = 24

    var body: some View {
        Image(systemName: isOn ? "checkmark" : "minus")
            .font(.system(size: size * 0.46, weight: .bold))
            .foregroundStyle(isOn ? Theme.accent : .primary)
            .frame(width: size, height: size)
            .background(isOn ? Color(.systemBackground) : Color.gray.opacity(0.15), in: Circle())
            .accessibilityHidden(true)
    }
}

/// The background of the account cards in settings and the sidebar's switcher.
struct MusicAccountCardBackground: View {
    enum Style {
        /// The platform's flowing mix artwork.
        case flowing(MusicProvider)
        /// A muted, still version for platforms without an account.
        case muted(MusicProvider)
    }

    let style: Style
    let size: CGSize

    var body: some View {
        switch style {
        case .flowing(let provider):
            Color(.systemBackground)
        case .muted(let provider):
            Color(.tertiarySystemBackground)
        }
    }

}
