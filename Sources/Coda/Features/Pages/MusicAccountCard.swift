import SwiftUI

/// A settings account card in the style of the home page's featured cards:
/// flowing platform color, the mark at the top and the text at the bottom.
struct MusicAccountCard<Mark: View, Center: View, Footer: View>: View {
    let background: MusicAccountCardBackground.Style
    let isOn: Bool
    @ViewBuilder let mark: () -> Mark
    @ViewBuilder let center: () -> Center
    @ViewBuilder let footer: () -> Footer
    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

    var body: some View {
        ZStack {
            MusicAccountCardBackground(style: background, size: MusicAccountCardLayout.size)
            center()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, Theme.Spacing.control)
                .offset(y: -6)
            VStack(alignment: .leading, spacing: 3) { footer() }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(Theme.Spacing.control)
        }
        .overlay(alignment: .topLeading) {
            mark()
                .shadow(color: .black.opacity(0.1), radius: 4)
                .padding(Theme.Spacing.control)
        }
        .overlay(alignment: .topTrailing) {
            MusicAccountCardSwitchMark(isOn: isOn)
                .padding(9)
        }
        .foregroundStyle(.white)
        .frame(width: MusicAccountCardLayout.size.width, height: MusicAccountCardLayout.size.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
        .contentShape(shape)
        .scaleEffect(isHovering && !reduceMotion ? 1.02 : 1)
        .animation(AppAnimation.spring, value: isHovering)
        .animation(AppAnimation.quick, value: isOn)
        .scrollAwareHover { isHovering = $0 }
    }
}

enum MusicAccountCardLayout {
    /// The featured card's proportions.
    static let size = CGSize(width: 160, height: 214)
    static let avatarSize: CGFloat = 76
}

/// A checkmark while the account is enabled, a bar while it is off.
struct MusicAccountCardSwitchMark: View {
    let isOn: Bool
    var size: CGFloat = 24

    var body: some View {
        Image(systemName: isOn ? "checkmark" : "minus")
            .font(.system(size: size * 0.46, weight: .bold))
            .foregroundStyle(isOn ? Theme.accent : .white)
            .frame(width: size, height: size)
            .background(isOn ? Color.white : .black.opacity(0.2), in: Circle())
            .accessibilityHidden(true)
    }
}

/// Shared by the settings cards and the sidebar's account switcher.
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
            FlowingMixArtwork(provider: provider, variant: 0, size: size)
        case .muted(let provider):
            LinearGradient(colors: [provider.palette[1], provider.palette[2]], startPoint: .top, endPoint: .bottom)
                .saturation(0.22)
                .overlay(Color.black.opacity(0.18))
        }
    }

}

/// The platform's mark and short name, as on the home page's cards.
struct MusicAccountCardMark: View {
    let provider: MusicProvider

    var body: some View {
        HStack(spacing: 5) {
            PlatformMark(provider: provider, size: 18)
            Text(provider.shortName).font(.system(size: 12, weight: .bold, design: .rounded)).lineLimit(1)
        }
    }
}
