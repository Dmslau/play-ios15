import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @StateObject private var accountsPresentation = MusicAccountsPresentation()
    @Environment(\.openDestination) private var openDestination
    @StateObject private var storageModel = StorageSpaceModel()
    @State private var pendingStorageDeletion: StorageItem?
    @State private var automaticCacheLimitMB: Int?
    @State private var showsDisclaimer = false
    @State private var uploadAlert = false
    @State private var uploadMessage = ""
    @StateObject private var customSourcesPresentation = CustomSourcesPresentation()
    @StateObject private var fileImporter = FilePicker()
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
        .alert("上传结果", isPresented: $uploadAlert) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(uploadMessage)
        }
    }

    private var settingsForm: some View {
        Form {
            MusicAccountsSection(presentation: accountsPresentation)
            #if os(macOS)
            AutoMixSettingsSection()
            #endif
            CustomSourcesSection(presentation: customSourcesPresentation)
            #if os(iOS)
            Section("自定义音源自动更新") {
                Button {
                    _ = Task {
                        await CustomSourceStore.shared.updateNow()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                        Text("立即更新音源")
                        Text("从所有已订阅的固定链接重新拉取最新脚本")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("立即更新音源")

                if let last = CustomSourceStore.shared.lastUpdateDate {
                    HStack {
                        Text("上次更新")
                        Spacer()
                        Text(last.formatted(date: .abbreviated, time: .shortened))
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            #endif
            #if os(iOS)
            PresetSourceLinksSection()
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
        #if os(iOS)
        Section("' + bytes([0xe6, 0x97, 0xa5, 0xe5, 0xbf, 0x97, 0xe4, 0xb8, 0x8e, 0xe8, 0xb0, 0x83, 0xe8, 0xaf, 0x95]) + b'") {
            HStack {
                Text("' + bytes([0xe5, 0x53, 0xf0, 0xe5, 0x9c, 0xb0]) + b'")
                Spacer()
                TextField("http://192.168.x.x:8080/logs", text: Binding(
                    get: { CodaLogger.shared.remoteUploadURL ?? "" },
                    set: { CodaLogger.shared.remoteUploadURL = $0.isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
                .autocapitalization(.none)
                .disableAutocorrection(true)
            }
            Button {
                Task {
                    await uploadLogsWithFeedback()
                }
            } label: {
                Label("' + bytes([0xe7, 0xac, 0xac, 0xe5, 0x88, 0xb6, 0xe7, 0x94, 0x9f]) + b'", systemImage: "arrow.up.circle")
            }
            .accessibilityLabel("' + bytes([0xe7, 0xac, 0xac, 0xe5, 0x88, 0xb6, 0xe6, 0x97, 0xa5, 0xe5, 0xbf, 0x97]) + b'")

            Button {
                CodaLogger.shared.clearLogs()
                uploadMessage = "' + bytes([0xe6, 0x97, 0xa5, 0xe5, 0xbf, 0x97, 0xe5, 0xbe, 0xae, 0xe5, 0x8a, 0xa0]) + b'"
                uploadAlert = true
            } label: {
                Label("' + bytes([0xe6,0xb8,0x85,0xe7,0x90,0x86]) + b'", systemImage: "trash")
            }
            .accessibilityLabel("' + bytes([0xe6,0xb8,0x85,0xe7,0x90,0x86,0xe6,0x9c,0xac,0xe5,0x91,0xbd,0xe6,0x97,0xa5,0xe5,0xbf,0x97]) + b'")
        }
        #if os(iOS)
        Section("音源自动切换") {
                Toggle("VIP 试听自动切第三方", isOn: .constant(true))
                Picker("第三方音源音质", selection: $settings.autoPreferSourceTargetQuality) {
                    Text("最低 (128k)").tag(AudioQuality.standard)
                    Text("最高").tag(AudioQuality.jymaster)
                }
                .pickerStyle(.menu)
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
        .navigationDestination(for: SettingsPage.self) { page in
            switch page {
            case .licenses:
                OpenSourceLicensesView()
            }
        }
    }

#if os(iOS)
    private func uploadLogsWithFeedback() async {
        guard let urlString = CodaLogger.shared.remoteUploadURL,
              let url = URL(string: urlString) else {
            uploadMessage = "\u672a\u914d\u7f6e\u670d\u52a1\u5668\u5730\u5740\uff0c\u4e0a\u4f20\u5931\u8d25"
            uploadAlert = true
            return
        }

        CodaLogger.shared.uploadLogs()

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10
        request.httpBody = "{}".data(using: .utf8)

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                uploadMessage = "\u65e5\u5fd6\u4e0a\u4f20\u6210\u529f"
            } else {
                uploadMessage = "\u4e0a\u4f20\u5931\u8d25\uff0c\u670d\u52a1\u5668\u54cd\u61c9\u5f02\u5e38"
            }
        } catch {
            uploadMessage = "\u4e0a\u4f20\u5931\u8d25\uff0c\u65e0\u6cd5\u8fde\u63a5\u5230\u670d\u52a1\u5668"
        }
        uploadAlert = true
    }

/// 独立的预置订阅链接列表视图，手动展开 10 个链接以避免 SwiftUI ForEach 被误解析为 TableColumn
private struct PresetSourceLinksSection: View {
    var body: some View {
        Section("订阅的固定音源链接") {
            _presetLinkRow(url: CustomSourceStore.presetSubscriptionURLs[0])
            _presetLinkRow(url: CustomSourceStore.presetSubscriptionURLs[1])
            _presetLinkRow(url: CustomSourceStore.presetSubscriptionURLs[2])
            _presetLinkRow(url: CustomSourceStore.presetSubscriptionURLs[3])
            _presetLinkRow(url: CustomSourceStore.presetSubscriptionURLs[4])
            _presetLinkRow(url: CustomSourceStore.presetSubscriptionURLs[5])
            _presetLinkRow(url: CustomSourceStore.presetSubscriptionURLs[6])
            _presetLinkRow(url: CustomSourceStore.presetSubscriptionURLs[7])
            _presetLinkRow(url: CustomSourceStore.presetSubscriptionURLs[8])
            _presetLinkRow(url: CustomSourceStore.presetSubscriptionURLs[9])
        }
    }

    @ViewBuilder
    private func _presetLinkRow(url: String) -> some View {
        Toggle(isOn: Binding(
            get: { CustomSourceStore.shared.isPresetSubscribed(url) },
            set: { newValue in
                CustomSourceStore.shared.togglePresetSubscription(url)
            }
        )) {
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text(URL(string: url)?.lastPathComponent ?? url)
                Text(url)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityLabel(URL(string: url)?.lastPathComponent ?? url)
    }
}
