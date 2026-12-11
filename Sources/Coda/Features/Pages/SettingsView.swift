import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @StateObject private var accountsPresentation = MusicAccountsPresentation()
    @Environment(\.openDestination) private var openDestination
    @StateObject private var storageModel = StorageSpaceModel()
    @State private var pendingStorageDeletion: StorageItem?
   @State private var automaticCacheLimitMB: Int?
   @StateObject private var fileImporter = FilePicker()
    @State private var showsDisclaimer = false
    @StateObject private var customSourcesPresentation = CustomSourcesPresentation()
    /// 诊断日志导出状态
    @State private var showsLogExport = false
    @State private var logExportURL: URL?
    #if os(iOS)
    /// Edit mode for the whole Form; only the custom-source section turns it on, to reorder.
    @State private var editMode: EditMode = .inactive
    #endif

    /// iPhone presents settings in a sheet with its own stack; Mac and iPad
    /// show them in the main content column and push shared destinations.
    private enum SettingsPage: Hashable {
        case licenses
    }

    private var usesMainColumn: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }

    var body: some View {
        // Login and custom-source sheets hang off this plain container, not the Form:
        // a sheet on the Form is rebuilt when iOS snapshots the app on the way to
        // the background, which reset a QR login the user was scanning elsewhere.
        VStack(spacing: 0) {
            settingsForm
                .accessibilityIdentifier("settingsForm")
        }
        .modifier(MusicAccountsPresenter(presentation: accountsPresentation))
        .modifier(CustomSourcesPresenter(presentation: customSourcesPresentation))
    }

    private var settingsForm: some View {
        Form {
            MusicAccountsSection(presentation: accountsPresentation)
            #if os(macOS)
            AutoMixSettingsSection()
            #endif
            CustomSourcesSection(presentation: customSourcesPresentation)
                        #if os(iOS)
            GitHubRepoSubscriptionSection(presentation: customSourcesPresentation)
            #endif
                        #if os(iOS)
            Section("杂项") {
                Picker("主题", selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                Toggle(isOn: $settings.keepNowPlayingAwake) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                        Text("播放页常亮")
                        Text("停留在播放页时屏幕不会自动锁定")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("播放页常亮")
                .accessibilityHint("停留在播放页时屏幕不会自动锁定")
                Toggle(isOn: $settings.mixWithOtherApps) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                        Text("允许与其他应用同时播放")
                        Text("锁屏、控制中心与车载将不显示播放的歌曲")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("允许与其他应用同时播放")
                .accessibilityHint("锁屏、控制中心与车载将不显示播放的歌曲")
                if UIDevice.current.userInterfaceIdiom == .phone {
                    Toggle(isOn: $settings.shakeToRotate) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text("摇一摇切换横竖屏")
                            Text("开启系统竖排方向锁定时也可切换")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("摇一摇切换横竖屏")
                    .accessibilityHint("开启系统竖排方向锁定时也可切换")
                }
            }
          #endif
           Section("界面行为") {
               Toggle("歌词页无操作3s后隐藏UI", isOn: $settings.autoHideLyricsUI)
           }
            #if os(iOS)
            Section("诊断") {
                Button {
                    logExportURL = CodaLogCollector.shared.export()
                    showsLogExport = true
                } label: {
                    Label("导出诊断日志", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .modifier(AccountActionStyle())
                .disabled(CodaLogCollector.shared.entries.isEmpty)

                Button(role: .destructive) {
                    CodaLogCollector.shared.clear()
                } label: {
                    Label("清空诊断日志", systemImage: "trash")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .modifier(AccountActionStyle())
                .disabled(CodaLogCollector.shared.entries.isEmpty)
            }
            #endif
             #if os(macOS)
            Section("外观") {
                Picker("主题", selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                Toggle("桌面歌词", isOn: $settings.showDesktopLyrics)
                if settings.showDesktopLyrics {
                    Toggle("桌面歌词水平居中", isOn: $settings.desktopLyricsCentered)
                }
                Text("在屏幕上悬浮显示当前歌词，可拖动调整位置")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            #endif

            StorageSpaceSections(model: storageModel, pendingDeletion: $pendingStorageDeletion,
                                 automaticLimitMB: automaticCacheLimitMB) {
                openDestination(.downloaded)
            }

            #if os(macOS)
            Section("通用") {
                NavigationLink(value: Destination.shortcuts) {
                    Label("快捷键", systemImage: "keyboard")
                }
                .pageFormNavigationRow()
            }
            #endif

            if account.provider == .netease { SyncSettingsSection() }

            if usesMainColumn {
                AboutSections(licensesRoute: Destination.openSourceLicenses, showsDisclaimer: $showsDisclaimer)
            } else {
                AboutSections(licensesRoute: SettingsPage.licenses, showsDisclaimer: $showsDisclaimer)
            }
        }
        .pageFormRows()
        .pageFormStyle()
        .nativeTabBarScrolling()
        .filePickerHost(fileImporter)
        #if os(iOS)
        // Only while reordering accounts or custom sources: native grips, as in the play queue.
        .environment(\.editMode, $editMode)
        #endif
        // Leaving settings ends any reordering; the edit mode above resets with the page.
        .onDisappear { SettingsReordering.shared.target = nil }
        .storageSpaceHost(model: storageModel, pendingDeletion: $pendingStorageDeletion,
                          automaticLimitMB: $automaticCacheLimitMB)
        .sheet(isPresented: $showsDisclaimer) { DisclaimerView() }
        #if os(iOS)
        .sheet(isPresented: $showsLogExport) {
            if let url = logExportURL {
                LogExportSheet(url: url)
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("暂无可导出的日志")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("请先产生一些应用日志（如联网播放、登录等），再点击导出。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            }
        }
        #endif
    }
}

/// 已订阅的 GitHub 音源仓库：更新时把每个仓库里全部 `.js` 文件作为音源导入。
private struct GitHubRepoSubscriptionSection: View {
    @ObservedObject private var store = CustomSourceStore.shared
    @ObservedObject var presentation: CustomSourcesPresentation

    var body: some View {
        Section {
            ForEach(CustomSourceStore.shared.subscribedGitHubRepoURLs, id: \.self) { url in
                HStack {
                    VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                        Text(URL(string: url)?.lastPathComponent ?? url)
                        Text(url)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Toggle(isOn: Binding(
                        get: { store.isRepoEnabled(url) },
                        set: { store.setRepoEnabled(url, enabled: $0) }
                    )) {}
                }
            }
            .onDelete { offsets in
                offsets.map { CustomSourceStore.shared.subscribedGitHubRepoURLs[$0] }.forEach { store.toggleRepoSubscription($0) }
            }
            Button {
                presentation.repoLink = ""
                presentation.showsRepoPrompt = true
            } label: {
                Label("添加 GitHub 仓库", systemImage: "link.badge.plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .modifier(AccountActionStyle())
            .disabled(presentation.isImporting)
            .alert("从 GitHub 仓库导入", isPresented: $presentation.showsRepoPrompt) {
                TextField("https://github.com/owner/repo", text: $presentation.repoLink)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                Button("导入") { presentation.importGitHubRepo(presentation.repoLink) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("输入 GitHub 音源仓库链接，更新时会把仓库里全部 .js 音源文件导入")
            }

            Button {
                _ = Task {
                    await CustomSourceStore.shared.updateNow()
                }
            } label: {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("立即更新音源")
                    Text("从所有已订阅的 GitHub 仓库重新拉取最新脚本")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .modifier(AccountActionStyle())
            .disabled(store.subscribedGitHubRepoURLs.isEmpty)

            if let last = CustomSourceStore.shared.lastUpdateDate {
                HStack {
                    Text("上次更新")
                    Spacer()
                    Text(last.formatted(date: .abbreviated, time: .shortened))
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let result = CustomSourceStore.shared.lastUpdateResult {
                HStack {
                    Text("上次更新结果")
                    Spacer()
                    Text(result)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("GitHub 音源仓库订阅")
        } footer: {
            Text("输入一个公开的 GitHub 仓库链接进行订阅；订阅后只保存链接，不立即导入。点击“立即更新音源”时会把所有已订阅仓库里的 `.js` 音源文件重新拉取并导入。")
        }
    }
}
