import SwiftUI

extension MusicProvider {
    var shortName: String {
        switch self {
        case .netease: return "网易云"
        case .qq: return "QQ音乐"
        case .kugou: return "酷狗"
        case .qishui: return "汽水"
        case .bodian: return "波点"
        }
    }

    /// The platform's mark with a plus, drawn in the player controls' line style.
    var addToPlaylistIcon: String {
        switch self {
        case .netease: return "PlaylistAddNetease"
        case .qq: return "PlaylistAddQQ"
        case .kugou: return "PlaylistAddKugou"
        case .qishui: return "PlaylistAddQishui"
        case .bodian: return "PlaylistAddBodian"
        }
    }

    /// Four related tones from the platform's icon, for its generated mix covers.
    var palette: [Color] {
        func rgb(_ value: UInt32) -> Color {
            Color(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
        }
        switch self {
        case .netease: return [0xFF2600, 0xFF8A7A, 0xD4142A, 0xFFB3AE].map(rgb)
        case .qq: return [0x12B86E, 0xF5CC1B, 0x0B8F72, 0x8ED65A].map(rgb)
        case .kugou: return [0x0062FF, 0x5FB2FF, 0x0040C2, 0x8FB4FF].map(rgb)
        case .qishui: return [0x18A83A, 0x9AD03A, 0x0B2A1C, 0x22B3A0].map(rgb)
        case .bodian: return [0x05C995, 0x3FD9B4, 0x067A63, 0x7FE3C6].map(rgb)
        }
    }
}

/// The platform's app icon.
struct PlatformBadge: View {
    let provider: MusicProvider
    var size: CGFloat = 24

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
        Group {
            if let icon = PlatformIcons.images[provider] {
                icon.resizable().interpolation(.high).scaledToFill()
            } else {
                provider.palette[0]
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.black.opacity(0.08), lineWidth: 0.5) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(provider.name)
    }
}

/// The platforms offering one merged result.
struct PlatformBadgeRow: View {
    let providers: [MusicProvider]
    var size: CGFloat = 22

    var body: some View {
        if !providers.isEmpty {
            HStack(spacing: size * 0.18) {
                ForEach(providers) { PlatformBadge(provider: $0, size: size) }
            }
            .fixedSize()
        }
    }
}

private enum PlatformIcons {
    static let images: [MusicProvider: Image] = {
        // The macOS packaging script embeds SwiftPM bundles in Contents/Resources.
        let bundle = Bundle.main.url(forResource: "Coda_CodaCore", withExtension: "bundle")
            .flatMap(Bundle.init(url:)) ?? .module
        var images: [MusicProvider: Image] = [:]
        for provider in MusicProvider.allCases {
            guard let url = bundle.url(forResource: provider.rawValue, withExtension: "png", subdirectory: "PlatformIcons"),
                  let file = PlatformImage(contentsOfFile: url.path) else { continue }
            images[provider] = Image(platformImage: file)
        }
        return images
    }()
}
