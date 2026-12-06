// Feed protocol reference: SodaM f43a22b and libresoda 5edd2ff.
import Foundation

struct QishuiListeningScene: Identifiable, Codable, Hashable {
    let title: String
    let mode: String
    let sceneID: Int?
    var id: String { mode }

    static let defaultRecommendation = Self(title: String(localized: "默认推荐"), mode: "default", sceneID: nil)

    static let preferences = [
        defaultRecommendation,
        Self(title: String(localized: "熟悉模式"), mode: "familiar", sceneID: nil),
        Self(title: String(localized: "新鲜模式"), mode: "fresh", sceneID: nil)
    ]
}

/// The last known modes, shown at once while fresh ones load.
enum QishuiSceneCache {
    private static func key(_ userID: String) -> String { "qishui.scenes.v1.\(userID)" }

    static func load(userID: String, defaults: UserDefaults = .standard) -> [QishuiListeningScene] {
        guard let data = defaults.data(forKey: key(userID)) else { return [] }
        return (try? JSONDecoder().decode([QishuiListeningScene].self, from: data)) ?? []
    }

    static func save(_ scenes: [QishuiListeningScene], userID: String, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(scenes) else { return }
        defaults.set(data, forKey: key(userID))
    }
}

struct QishuiFeedState: Codable, Hashable {
    enum Kind: Codable, Hashable {
        case scene(QishuiListeningScene)
        case radio(id: String, QishuiRadioReference)
    }

    let kind: Kind
    let startedAt: Int64
    var requestCount = 0
    var cursor = ""
    var hasMore = true
}

struct QishuiFeedPage {
    let songs: [ProviderSong]
    let state: QishuiFeedState
}

struct QishuiPlayedMedia {
    let id: String
    let duration: Int
    let milliseconds: Int

    init?(track: Track?, position: TimeInterval) {
        guard let track, let id = track.platformSong?.qishui?.trackID,
              !id.isEmpty, track.duration.isFinite, position.isFinite, position > 0 else { return nil }
        self.id = id
        duration = Int(max(0, track.duration))
        milliseconds = Int(min(position, max(0, track.duration)) * 1000)
    }
}

/// A request for the next batch of Qishui songs.
struct QishuiFeedRequest {
    let userID: String
    let page: Int
    let scene: QishuiListeningScene
    let feed: QishuiFeedState

    var url: URL? {
        // Scene mode and queue type line up; the recommendation mode is the
        // one without a server-side ID.
        let queueType = scene.sceneID == nil ? "default" : scene.mode
        return QishuiMusicAPI.buildURL(
            path: "/v2/feed/list",
            query: [
                "channel": "qishui",
                "device_id": QishuiPassportSession.deviceID,
                "is_feed": "1",
                "music_scene": "audio",
                "need_liked": "1",
                "page": "\(page)",
                "page_size": "20",
                "queue_type": queueType,
                "scene_id": scene.sceneID.map(String.init) ?? "",
                "user_id": userID
            ]
        )
    }

    func headers() -> [String: String] {
        var headers = QishuiMusicAPI.baseHeaders(userID: userID)
        headers["x-qishui-req"] = QishuiPlayback.requestHeader(cursor: feed.cursor)
        return headers
    }
}

/// The list of listening scenes from the home request, with the saved modes
/// first, then the server scenes in the order returned.
enum QishuiListeningSceneList {
    static func load(userID: String, defaults: UserDefaults = .standard) async -> [QishuiListeningScene] {
        let cached = QishuiSceneCache.load(userID: userID, defaults: defaults)
        let scenes = await QishuiMusicAPI.listeningScenes(userID: userID)
        if scenes.isEmpty {
            if !cached.isEmpty { return cached }
            return [QishuiListeningScene.defaultRecommendation]
        }
        QishuiSceneCache.save(scenes, userID: userID, defaults: defaults)
        // Only the modes the user keeps, in their order. Server queue types
        // arrive as "scene_mode_<name>"; the immersion mode's queue type is
        // not known ahead of time, so it is matched by its title instead.
        let order = ["default", "breakup", "familiar", "emo", "dj", "douyin_roam"]
        func rank(of scene: QishuiListeningScene) -> Int? {
            let key = scene.mode.hasPrefix("scene_mode_")
                ? String(scene.mode.dropFirst("scene_mode_".count)) : scene.mode
            if let index = order.firstIndex(of: key) { return index }
            if scene.title.contains("沉浸") { return 6 }
            if key == "heal" { return 7 }
            return nil
        }
        return (QishuiListeningScene.preferences + scenes)
            .compactMap { scene in rank(of: scene).map { (rank: $0, scene: scene) } }
            .sorted { $0.rank < $1.rank }
            .map(\.scene)
    }
}
