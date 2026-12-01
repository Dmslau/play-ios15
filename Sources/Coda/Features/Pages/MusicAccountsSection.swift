import SwiftUI

/// Presentation state for the account section. Sheets, alerts and dialogs are
/// hosted on the settings Form (see `MusicAccountsPresenter`): on iOS a
/// presentation attached to a Section/row is torn down when the List re-renders.
@MainActor
final class MusicAccountsPresentation: ObservableObject {
    @Published var addingProvider: MusicProvider?
    @Published var errorMessage: String?
    @Published var pendingRemoval: MusicAccount?
}

struct MusicAccountsSection: View {
    @ObservedObject private var manager = MusicAccountManager.shared
    @ObservedObject private var aggregate = AggregateMode.shared
    @ObservedObject var presentation: MusicAccountsPresentation

    var body: some View {
        Section {
            // Shared scrolling keeps iPadOS 16 finger taps on the cards and
            // their remove buttons near the row's top and bottom edges.
            ScenePreservingScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(manager.accounts) { item in accountCard(item) }
                    ForEach(guestProviders) { provider in guestCard(provider) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
            .listRowInsets(EdgeInsets())
            #if os(macOS)
            // The page form pads its rows by 12; cards scroll to the section's edges, not past them.
            .padding(.horizontal, -12)
            .mask(Rectangle().padding(.horizontal, -12))
            #endif
            .accessibilityIdentifier("musicAccountCards")
            .disabled(manager.isSwitching)
            Menu {
                ForEach(MusicProvider.allCases) { provider in
                    Button(provider.name) {
                        // Scanning adds the account to the list; the enabled ones stay as they are.
                        presentation.addingProvider = provider
                    }
                }
            } label: {
                actionLabel("添加账号", systemImage: "person.badge.plus")
            }
            .modifier(AccountActionStyle(isMenu: true))
            .disabled(manager.isSwitching)
            Button {
                do {
                    Platform.copyToPasteboard(string: try manager.exportLoginData())
                    ToastCenter.shared.show("登录数据已复制到剪贴板")
                } catch { presentation.errorMessage = error.localizedDescription }
            } label: {
                actionLabel("导出登录数据到剪贴板", systemImage: "square.and.arrow.up")
            }
            .modifier(AccountActionStyle())
            .disabled(manager.isSwitching)
            Button {
                do {
                    let count = try manager.importLoginData(Platform.pasteboardString ?? "")
                    Task {
                        if !AccountStore.shared.hasAuthCookie { await aggregate.adoptBase() }
                        await aggregate.refresh(force: true)
                    }
                    ToastCenter.shared.show(count > 0 ? "已导入 \(count) 个账号，可在列表中启用" : "当前账号已登录，无需重复导入")
                } catch { presentation.errorMessage = error.localizedDescription }
            } label: {
                actionLabel("从剪贴板导入登录数据", systemImage: "square.and.arrow.down")
            }
            .modifier(AccountActionStyle())
            .disabled(manager.isSwitching)
            if manager.isSwitching { ProgressView("正在更新账号…") }
        } header: {
            Text("账号管理")
        } footer: {
            Text("轻点卡片启用或关闭账号，启用的账号会聚合歌单与首页推荐；每个平台同时启用一个账号。长按或右键点按可移除账号。")
        }
        .task(id: "\(manager.currentID ?? "guest")|\(manager.accounts.map { "\($0.id):\($0.credentials.hashValue)" }.sorted().joined(separator: "|"))") {
            do { try manager.rememberCurrent() } catch { presentation.errorMessage = error.localizedDescription }
            await manager.refreshMemberships()
        }
    }
    private func accountCard(_ item: MusicAccount) -> some View {
        let isOn = aggregate.isUsing(item)
        let isBase = isOn && manager.currentID == item.id
        return MusicAccountCard(background: isOn ? .flowing(item.provider) : .muted(item.provider), isOn: isOn) {
            MusicAccountCardMark(provider: item.provider)
        } center: {
            CachedAsyncImage(url: item.avatarURL.flatMap(URL.init(string:))) {
                ZStack {
                    Circle().fill(.white.opacity(0.25))
                    Text(String(item.nickname.prefix(1)))
                        .font(.system(size: 28, weight: .semibold))
                }
            }
            .frame(width: MusicAccountCardLayout.avatarSize, height: MusicAccountCardLayout.avatarSize)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 2))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        } footer: {
            HStack(spacing: 5) {
                // The white rim keeps the dot readable on any platform's color.
                AccountValidityBadge(status: manager.validity(for: item))
                    .padding(2)
                    .background(.white, in: Circle())
                Text(isBase ? membershipTitle(item) + String(localized: " · 主账号") : membershipTitle(item)).font(.system(size: 12)).opacity(0.95).lineLimit(1)
            }
            Text(item.nickname).font(.system(size: 15, weight: .semibold)).lineLimit(1)
        }
        .onTapGesture { toggle(item) }
        .contextMenu {
            Button(isOn ? "关闭账号" : "启用账号", systemImage: isOn ? "minus" : "checkmark") { toggle(item) }
            if isOn, !isBase {
                // Cloud, recents and downloads belong to one account.
                Button("设为主账号", systemImage: "person.crop.circle.badge.checkmark") {
                    Task { await perform { try await aggregate.setBase(item) } }
                }
            }
            Button("移除账号", systemImage: "minus.circle", role: .destructive) { presentation.pendingRemoval = item }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : [.isButton])
        .accessibilityValue(isOn ? "已启用" : "已关闭")
        .accessibilityHint(isOn ? "轻点关闭此账号" : "轻点启用此账号")
        .accessibilityAction { toggle(item) }
        .accessibilityAction(named: "移除账号") { presentation.pendingRemoval = item }
    }

    private func toggle(_ item: MusicAccount) {
        Task { await perform { try await aggregate.toggle(item) } }
    }

    /// Platforms without a saved account.
    private var guestProviders: [MusicProvider] {
        let saved = Set(manager.accounts.map(\.provider))
        return MusicProvider.allCases.filter { !saved.contains($0) }
    }

    /// A blank card for a platform with no account: tapping it adds one.
    private func guestCard(_ provider: MusicProvider) -> some View {
        MusicAccountCard(background: .muted(provider), isOn: false) {
            MusicAccountCardMark(provider: provider)
        } center: {
            ZStack {
                Circle().fill(.white.opacity(0.15))
                Circle().strokeBorder(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                Image(systemName: "person.fill").font(.system(size: 28)).opacity(0.85)
            }
            .frame(width: MusicAccountCardLayout.avatarSize, height: MusicAccountCardLayout.avatarSize)
        } footer: {
            Text("未登录").font(.system(size: 12)).opacity(0.9).lineLimit(1)
            Text("轻点登录").font(.system(size: 15, weight: .semibold)).lineLimit(1)
        }
        .onTapGesture { presentation.addingProvider = provider }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(provider.name)，未登录")
        .accessibilityHint("轻点登录后启用")
        .accessibilityAction { presentation.addingProvider = provider }
    }

    /// The label spans the row so the whole row, not just its text, is tappable.
    private func actionLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }

    private func perform(_ action: () async throws -> Void) async {
        do { try await action() } catch { presentation.errorMessage = error.localizedDescription }
    }
    private func membershipTitle(_ item: MusicAccount) -> String { manager.membershipTitle(for: item) }
}

/// Whether the saved login still works on its platform: green valid, red expired,
/// gray while checking or when the platform cannot tell.
struct AccountValidityBadge: View {
    let status: MusicAccountValidity

    var body: some View {
        StatusDot(color: color, isChecking: status == .checking, help: status.rawValue,
                  accessibilityLabel: "登录状态：\(status.rawValue)")
    }

    private var color: Color {
        switch status {
        case .valid: return .green
        case .invalid: return .red
        case .checking, .unknown: return .gray
        }
    }
}

/// An 8 pt status dot that breathes while a check runs.
struct StatusDot: View {
    let color: Color
    var isChecking = false
    let help: String
    let accessibilityLabel: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The timeline is paused unless the dot is breathing.
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isPulsing)) { context in
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .opacity(opacity(at: context.date))
        }
        .frame(width: 8, height: 8)
        .animation(.easeInOut(duration: 0.25), value: color)
        .animation(.easeInOut(duration: 0.25), value: isChecking)
        .help(help)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
    }

    private var isPulsing: Bool { isChecking && !reduceMotion }

    private func opacity(at date: Date) -> Double {
        guard isChecking else { return 1 }
        guard isPulsing else { return 0.5 }
        let phase = (sin(date.timeIntervalSinceReferenceDate * .pi / 0.75) + 1) / 2
        return 0.25 + 0.55 * phase
    }
}

/// macOS Forms draw Buttons bordered and Menus as native pop-up buttons with
/// their own icon metrics; render all account actions through one button style
/// and one label layout so icons share a column and titles line up.
struct AccountActionStyle: ViewModifier {
    var isMenu = false

    func body(content: Content) -> some View {
        #if os(macOS)
        Group {
            if isMenu {
                content.menuStyle(.button).menuIndicator(.hidden)
            } else {
                content
            }
        }
        // Plain lets a Menu render its SwiftUI label instead of a native pop-up button.
        .buttonStyle(.plain)
        .labelStyle(AccountActionLabelStyle())
        .foregroundStyle(Theme.accent)
        .tint(Theme.accent)
        #else
        content
        #endif
    }
}

#if os(macOS)
private struct AccountActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
                .frame(width: 20, alignment: .center)
            configuration.title
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
#endif

/// Apply to the settings Form, not to a Section, so presentations survive List updates.
struct MusicAccountsPresenter: ViewModifier {
    @ObservedObject var presentation: MusicAccountsPresentation
    @ObservedObject private var manager = MusicAccountManager.shared

    func body(content: Content) -> some View {
        content
            .sheet(item: $presentation.addingProvider) { LoginSheet(addingProvider: $0) }
            .alert("账号操作失败", isPresented: Binding(get: { presentation.errorMessage != nil }, set: { if !$0 { presentation.errorMessage = nil } })) {
                Button("好", role: .cancel) { presentation.errorMessage = nil }
            } message: { Text(presentation.errorMessage ?? "") }
            .confirmationDialog("移除此账号？", isPresented: Binding(get: { presentation.pendingRemoval != nil }, set: { if !$0 { presentation.pendingRemoval = nil } }), titleVisibility: .visible) {
                if let item = presentation.pendingRemoval {
                    Button("移除账号", role: .destructive) {
                        Task {
                            do { try await manager.remove(item) } catch { presentation.errorMessage = error.localizedDescription }
                            presentation.pendingRemoval = nil
                        }
                    }
                }
                Button("取消", role: .cancel) { presentation.pendingRemoval = nil }
            } message: { Text("移除本机保存的登录凭证，之后可以重新登录。") }
    }
}

struct LoginSheet: View {
    /// Set when adding an account from account management: scan for this platform without switching to it.
    var addingProvider: MusicProvider? = nil
    @EnvironmentObject private var account: AccountStore
    var body: some View {
        let provider = addingProvider ?? account.provider
        if provider == .netease { NeteaseLoginSheet(addsAccount: addingProvider != nil) }
        else { PlatformLoginSheet(provider: provider, addsAccount: addingProvider != nil) }
    }
}
