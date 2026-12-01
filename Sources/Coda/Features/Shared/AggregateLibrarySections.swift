import SwiftUI

/// The badges of the aggregated platforms.
struct AggregatePlatformList: View {
    @ObservedObject private var mode = AggregateMode.shared

    var body: some View {
        HStack(spacing: Theme.Spacing.tight) {
            ForEach(mode.providers) { PlatformBadge(provider: $0, size: 18) }
        }
    }
}

/// Every signed-in platform's playlists, in two horizontally scrolling rows.
struct AggregateLibrarySections: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var mode = AggregateMode.shared
    @Environment(\.openDestination) private var openDestination
    var sectionSpacing: CGFloat = Theme.Spacing.control
    /// The enclosing List already insets its section contents.
    var insetsHeaders = true

    private struct Entry: Identifiable {
        let playlist: PlaylistSummary
        let provider: MusicProvider
        var id: String { "\(provider.rawValue):\(playlist.id)" }
    }

    private func entries(_ include: (PlaylistSummary, MusicProvider) -> Bool) -> [Entry] {
        mode.providers.flatMap { provider in
            mode.playlists(of: provider).filter { include($0, provider) }.map { Entry(playlist: $0, provider: provider) }
        }
    }

    private func isLiked(_ playlist: PlaylistSummary, on provider: MusicProvider) -> Bool {
        playlist.isLikedSongsList || playlist.id == account.likedSongsPlaylist?.id
    }

    var body: some View {
        // Every platform's 「我喜欢」 leads, then the lists the user made.
        let liked = entries { isLiked($0, on: $1) }
        let created = entries { !isLiked($0, on: $1) && mode.isCreated($0, on: $1) }
        let saved = entries { !isLiked($0, on: $1) && !mode.isCreated($0, on: $1) }
        section("我的歌单", entries: liked + created)
        if !saved.isEmpty { section("收藏的歌单", entries: saved) }
        ForEach(mode.providers.filter { mode.libraries[$0]?.error != nil }) { provider in
            HStack(spacing: Theme.Spacing.small) {
                PlatformBadge(provider: provider, size: 20)
                Text(mode.libraries[provider]?.error ?? "").lineLimit(2).foregroundStyle(.secondary)
                Button("重试") { Task { await mode.refresh(force: true) } }
            }
            .font(Theme.Typography.secondary)
            .padding(.horizontal, insetsHeaders ? Theme.Layout.contentInset : 0)
        }
    }

    private func section(_ title: LocalizedStringKey, entries: [Entry]) -> some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            SectionHeader(title: title, subtitle: "\(entries.count)")
                .padding(.horizontal, insetsHeaders ? Theme.Layout.contentInset : 0)
            if entries.isEmpty {
                Group {
                    if mode.loadingProviders.isEmpty { Text("暂无歌单") } else { ProgressView() }
                }
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                HomeCoverShelf(items: entries, cardWidth: Theme.Layout.cardSize) { entry in
                    Button { openDestination(.playlist(entry.playlist.id)) } label: {
                        PlaylistCoverCard(playlist: entry.playlist,
                                          subtitle: String(localized: "\(entry.playlist.trackCount) 首歌曲"),
                                          badge: entry.provider)
                    }
                    .buttonStyle(.interactiveCard)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}
