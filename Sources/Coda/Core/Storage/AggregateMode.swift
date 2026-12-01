import Combine
import Foundation

/// Uses every enabled account at once. One of them is the base for single-account
/// pages (cloud, recents, downloads); this store adds the other platforms' libraries.
@MainActor
final class AggregateMode: ObservableObject {
    static let shared = AggregateMode()

    struct Library {
        let userID: String
        var playlists: [PlaylistSummary] = []
        var likedIDs: Set<Int> = []
        var error: String?
    }

    /// Platforms whose accounts are signed in but switched off.
    @Published private(set) var disabledProviders: Set<MusicProvider>
    /// Libraries of the platforms other than the active one, which `AccountStore` owns.
    @Published private(set) var libraries: [MusicProvider: Library] = [:]
    @Published private(set) var loadingProviders: Set<MusicProvider> = []
    private var gates: [MusicProvider: PanelRefreshGate] = [:]
    private var pendingLikes: Set<Int> = []
    private var account: AccountStore { .shared }
    private var manager: MusicAccountManager { .shared }

    private static let disabledKey = "music.aggregate.disabledProviders"
    private static let baseKey = "music.aggregate.baseProvider"
    private let defaults = UserDefaults.standard

    private init() {
        disabledProviders = Set((defaults.stringArray(forKey: Self.disabledKey) ?? []).compactMap(MusicProvider.init(rawValue:)))
    }

    /// Signed-in and enabled platforms, in the app's platform order.
    var providers: [MusicProvider] {
        MusicProvider.allCases.filter { isEnabled($0) && userID(of: $0) != nil }
    }

    /// The account each platform is used with.
    func account(of provider: MusicProvider) -> MusicAccount? {
        guard let userID = userID(of: provider) else { return nil }
        return manager.accounts.first { $0.provider == provider && $0.userID == userID }
    }

    func userID(of provider: MusicProvider) -> String? {
        if provider == account.provider { return account.isLoggedIn ? account.displayUserID : nil }
        guard let live = manager.liveUserID(of: provider),
              manager.accounts.contains(where: { $0.provider == provider && $0.userID == live }) else { return nil }
        return live
    }

    // MARK: - Enabling

    func isEnabled(_ provider: MusicProvider) -> Bool { !disabledProviders.contains(provider) }

    /// Whether the base account's platform is one of the enabled, signed-in ones.
    var isBaseEnabled: Bool { isEnabled(account.provider) && account.hasAuthCookie }

    /// Whether this account's playlists and recommendations are shown.
    func isUsing(_ item: MusicAccount) -> Bool {
        isEnabled(item.provider) && (manager.currentID == item.id || manager.liveUserID(of: item.provider) == item.userID)
    }

    /// A platform uses one account at a time: enabling a second one replaces the first.
    func toggle(_ item: MusicAccount) async throws {
        if isUsing(item) {
            setEnabled(false, provider: item.provider)
            await adoptBase()
        } else {
            if item.provider == account.provider {
                try await manager.makeBase(item)
            } else {
                try manager.useSession(of: item)
            }
            setEnabled(true, provider: item.provider)
            await adoptBase()
            await refresh(force: true)
        }
        account.objectWillChange.send()
    }

    func setEnabled(_ enabled: Bool, provider: MusicProvider) {
        guard enabled != isEnabled(provider) else { return }
        if enabled { disabledProviders.remove(provider) } else { disabledProviders.insert(provider) }
        defaults.set(disabledProviders.map(\.rawValue).sorted(), forKey: Self.disabledKey)
        gates[provider]?.invalidate()
        if !enabled {
            libraries[provider] = nil
            loadingProviders.remove(provider)
        }
        account.objectWillChange.send()
    }

    // MARK: - Base account

    func setBase(_ item: MusicAccount) async throws {
        try await manager.makeBase(item)
        setEnabled(true, provider: item.provider)
        defaults.set(item.provider.rawValue, forKey: Self.baseKey)
        await refresh(force: true)
    }

    /// Keeps the base on an enabled account, returning to the chosen platform once
    /// it is enabled again. True when another account was adopted.
    @discardableResult
    func adoptBase() async -> Bool {
        guard !manager.isSwitching else { return false }
        let saved = Set(manager.accounts.map(\.provider))
        let candidates = MusicProvider.allCases.filter {
            isEnabled($0) && (saved.contains($0) || ($0 == account.provider && account.hasAuthCookie))
        }
        let chosen = defaults.string(forKey: Self.baseKey).flatMap(MusicProvider.init(rawValue:)) ?? account.provider
        guard let target = Self.base(chosen: chosen, current: account.provider, candidates: candidates) else { return false }
        if defaults.string(forKey: Self.baseKey) == nil { defaults.set(target.rawValue, forKey: Self.baseKey) }
        guard target != account.provider || !account.hasAuthCookie else { return false }
        let owned = manager.accounts.filter { $0.provider == target }
        let live = manager.liveUserID(of: target)
        guard let item = owned.first(where: { $0.userID == live }) ?? owned.last else { return false }
        do { try await manager.makeBase(item) } catch { return false }
        return true
    }

    nonisolated static func base(chosen: MusicProvider, current: MusicProvider, candidates: [MusicProvider]) -> MusicProvider? {
        if candidates.contains(chosen) { return chosen }
        return candidates.contains(current) ? current : candidates.first
    }

    // MARK: - Library

    func invalidate() { gates.values.forEach { $0.invalidate() } }

    /// Loads the other platforms side by side; a slow one never holds back the rest.
    func refresh(force: Bool = false) async {
        manager.restoreInactiveSessions()
        let active = providers.filter { $0 != account.provider }
        for provider in libraries.keys where !active.contains(provider) { libraries[provider] = nil }
        await withTaskGroup(of: Void.self) { group in
            for provider in active { group.addTask { await self.load(provider, force: force) } }
        }
    }

    private func load(_ provider: MusicProvider, force: Bool) async {
        guard let userID = userID(of: provider) else { return }
        if libraries[provider]?.userID != userID { libraries[provider] = Library(userID: userID) }
        let gate = gates[provider] ?? PanelRefreshGate()
        gates[provider] = gate
        guard let ticket = gate.begin(key: "\(userID):\(MusicProviderContext.shared.ticket)", lifetime: 300, force: force) else { return }
        loadingProviders.insert(provider)
        var success = false
        defer {
            if gate.isCurrent(ticket) { loadingProviders.remove(provider) }
            gate.finish(ticket, success: success)
        }
        do {
            try await MusicProviderContext.scope(provider) {
                if provider == .qq, await QQMusicAuth.shared.refreshCredentialIfNeeded() {
                    manager.syncLiveSession(of: .qq)
                }
                let uid = Int(userID) ?? 0
                let playlists = try await NeteaseAPI.userPlaylists(uid: uid)
                guard accepts(ticket, gate, provider, userID) else { return }
                libraries[provider]?.playlists = playlists
                account.objectWillChange.send()
                let liked: [Int]
                if provider == .netease || provider == .qq {
                    liked = try await NeteaseAPI.likedTrackIDs(uid: uid)
                } else if let list = playlists.first(where: \.isLikedSongsList) {
                    liked = try await NeteaseAPI.playlistDetail(id: list.id).playlist.tracks.map(\.id)
                } else { liked = [] }
                guard accepts(ticket, gate, provider, userID) else { return }
                if pendingLikes.isEmpty { libraries[provider]?.likedIDs = Set(liked) }
                libraries[provider]?.error = nil
                success = true
            }
        } catch is CancellationError { return }
        catch {
            guard accepts(ticket, gate, provider, userID) else { return }
            libraries[provider]?.error = error.localizedDescription
        }
        account.objectWillChange.send()
    }

    private func accepts(_ ticket: PanelRefreshGate.Ticket, _ gate: PanelRefreshGate,
                         _ provider: MusicProvider, _ userID: String) -> Bool {
        isEnabled(provider) && gate.accepts(ticket) && libraries[provider]?.userID == userID
    }

    /// A platform's whole library: 「我喜欢」 first, then created, then saved playlists.
    func playlists(of provider: MusicProvider) -> [PlaylistSummary] {
        let all = provider == account.provider ? account.userPlaylists : libraries[provider]?.playlists ?? []
        let liked = provider == account.provider ? account.likedSongsPlaylist?.id : all.first(where: \.isLikedSongsList)?.id
        return all.filter { $0.id == liked }
            + all.filter { $0.id != liked && isCreated($0, on: provider) }
            + all.filter { $0.id != liked && !isCreated($0, on: provider) }
    }

    func isCreated(_ playlist: PlaylistSummary, on provider: MusicProvider) -> Bool {
        if provider == account.provider {
            return playlist.id == account.likedSongsPlaylist?.id || account.createdPlaylists.contains { $0.id == playlist.id }
        }
        if playlist.isLikedSongsList { return true }
        if playlist.subscribed { return false }
        return provider == .qishui || owns(creatorID: playlist.creator?.userId, on: provider)
    }

    /// NetEase reports its own user IDs; the other platforms' lists carry the active profile.
    func owns(creatorID: Int?, on provider: MusicProvider) -> Bool {
        guard let creatorID else { return false }
        if provider == .netease, provider != account.provider { return String(creatorID) == libraries[.netease]?.userID }
        return creatorID == account.profile?.userId
    }

    // MARK: - Favorites

    func isLiked(_ trackID: Int) -> Bool { libraries.values.contains { $0.likedIDs.contains(trackID) } }

    func likedIDs(of provider: MusicProvider) -> Set<Int> {
        provider == account.provider ? account.likedTrackIDs : libraries[provider]?.likedIDs ?? []
    }

    func toggleLike(trackID: Int, on provider: MusicProvider) async {
        guard provider.supportsFavoriteChanges else { return }
        guard libraries[provider] != nil else {
            ToastCenter.shared.show(String(localized: "启用\(provider.name)账号后即可收藏歌曲"))
            return
        }
        guard pendingLikes.insert(trackID).inserted else { return }
        defer {
            pendingLikes.remove(trackID)
            gates[provider]?.invalidate()
        }
        gates[provider]?.invalidate()
        let like = !isLiked(trackID)
        let userID = libraries[provider]?.userID
        set(trackID, liked: like, on: provider)
        do {
            try await MusicProviderContext.scope(provider) { try await NeteaseAPI.likeTrack(id: trackID, like: like) }
        } catch {
            guard libraries[provider]?.userID == userID else { return }
            set(trackID, liked: !like, on: provider)
            ToastCenter.shared.show(error.localizedDescription)
        }
        NowPlayingManager.shared.refreshLikeState()
    }

    private func set(_ trackID: Int, liked: Bool, on provider: MusicProvider) {
        if liked { libraries[provider]?.likedIDs.insert(trackID) } else { libraries[provider]?.likedIDs.remove(trackID) }
        account.objectWillChange.send()
    }

    // MARK: - Playlist edits

    func insert(_ playlist: PlaylistSummary, on provider: MusicProvider) {
        guard libraries[provider] != nil else { return }
        libraries[provider]?.playlists.removeAll { $0.id == playlist.id }
        libraries[provider]?.playlists.insert(playlist, at: 0)
        gates[provider]?.invalidate()
    }

    func rename(playlistID: Int, name: String, on provider: MusicProvider) {
        guard let index = libraries[provider]?.playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        libraries[provider]?.playlists[index].name = name
        gates[provider]?.invalidate()
    }

    func remove(playlistID: Int, on provider: MusicProvider) {
        libraries[provider]?.playlists.removeAll { $0.id == playlistID }
        gates[provider]?.invalidate()
    }
}
