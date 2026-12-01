import SwiftUI

// MARK: - Toplist grid

struct ToplistGrid: View {
    let toplists: [ToplistItem]

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 300, maximum: 420), spacing: Theme.Spacing.group)],
            alignment: .leading, spacing: Theme.Spacing.section
        ) {
            ForEach(toplists) { toplist in
                NavigationLink(value: Destination.playlist(toplist.id)) {
                    HStack(spacing: Theme.Spacing.component) {
                        CachedAsyncImage(url: toplist.coverImgUrl?.resizedImageURL(256))
                            .frame(width: 110, height: 110)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text(toplist.name)
                                .font(Theme.Typography.secondary.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(toplist.updateFrequency ?? "")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.tertiary)
                            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                                ForEach(Array(toplist.tracks.prefix(3).enumerated()), id: \.offset) { i, preview in
                                    Text("\(i + 1). \(preview.first) - \(preview.second)")
                                        .font(Theme.Typography.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(Theme.Spacing.control)
                    .background(.primary.opacity(0.04),
                                in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Every aggregated platform's charts, grouped by platform.
struct ToplistsView: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    @ObservedObject private var model = HomeViewModel.aggregateToplists

    var body: some View {
        let providers = aggregate.providers
        ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.discoverySection) {
                ForEach(providers.filter { $0.supports(.toplists) }) { provider in
                    VStack(alignment: .leading, spacing: Theme.Spacing.component) {
                        HStack(spacing: Theme.Spacing.small) {
                            PlatformBadge(provider: provider, size: 24).accessibilityHidden(true)
                            SectionHeader(title: LocalizedStringKey(provider.name))
                        }
                        if let charts = model.toplistsByProvider[provider], !charts.isEmpty {
                            ToplistGrid(toplists: charts)
                        } else if model.failedToplistProviders.contains(provider) {
                            ErrorStateView(message: String(localized: "网络连接失败")) {
                                Task { await model.loadToplists(of: providers, force: true) }
                            }
                        } else if model.toplistsByProvider[provider] == nil {
                            ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                        } else {
                            Text("暂无内容").foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 120)
                        }
                    }
                }
                PlayerClearanceSpacer()
            }
            .padding(Theme.Layout.contentInset)
        }
        .navigationTitle("排行榜")
        .panelRefresh(key: "aggregate-toplists:\(providers.map(\.rawValue).joined(separator: "|"))") { force in
            await model.loadToplists(of: providers, force: force)
        }
    }
}
