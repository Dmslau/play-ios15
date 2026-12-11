import Foundation
import os.log

/// 音源解析决策日志，用于远程调试 VIP/试听片段切换问题。
private let sourceLog = Logger(subsystem: "wow.caicai.coda", category: "playback-source-resolver")

/// Why a track cannot play, in words the listener can act on.
struct PlaybackFailure: Equatable, Sendable {
    let platform: String
    /// What the track's own platform answered.
    let official: String?
    var sources: [UnblockResolver.Failure] = []

    /// The song and each thing that was tried, one per line.
    func message(for track: Track) -> String {
        ([String(localized: "《\(track.name)》无法播放")] + lines).joined(separator: "\n")
    }

    var lines: [String] {
        var lines: [String] = []
        if let official { lines.append(Self.line(platform, official)) }
        if let custom = sources.first(where: { $0.source.isImported }) {
            lines.append(Self.line(custom.source.displayName, custom.reason))
        }
        // Platforms that failed the same way share a line.
        var grouped: [(reason: String, names: [String])] = []
        for failure in sources where !failure.source.isImported {
            if let index = grouped.firstIndex(where: { $0.reason == failure.reason }) {
                grouped[index].names.append(failure.source.displayName)
            } else {
                grouped.append((failure.reason, [failure.source.displayName]))
            }
        }
        lines += grouped.map { Self.line($0.names.joined(separator: "、"), $0.reason) }
        return lines
    }

    private static func line(_ name: String, _ reason: String) -> String {
        // Platform errors often open with the platform's own name.
        reason.hasPrefix(name) ? reason : "\(name)：\(reason)"
    }

    static func describe(_ error: Error) -> String {
        let error = ConnectivityFailure.unwrapped(error)
        if error is CancellationError { return String(localized: "请求被取消") }
        let value = error as NSError
        guard value.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch value.code {
        case NSURLErrorTimedOut: return String(localized: "连接超时")
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
            return String(localized: "没有网络连接")
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return String(localized: "找不到服务器（域名解析失败）")
        case NSURLErrorCannotConnectToHost: return String(localized: "无法连接服务器")
        case NSURLErrorNetworkConnectionLost: return String(localized: "网络连接中断")
        case NSURLErrorCancelled: return String(localized: "请求被取消")
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid:
            return String(localized: "服务器证书无效")
        case NSURLErrorBadServerResponse: return String(localized: "服务器响应异常")
        default: return value.localizedDescription
        }
    }
}

/// NetEase answers a refused song with a code and the song's fee type.
enum NeteaseRefusal {
    static func describe(code: Int?, fee: Int) -> String {
        switch fee {
        case 1: return String(localized: "VIP 专属，当前账号没有播放权限")
        case 4: return String(localized: "付费专辑，需要购买")
        default: break
        }
        switch code {
        case 404, -110, -105: return String(localized: "无版权或已下架")
        case 301: return String(localized: "需要登录")
        case let code? where code != 200: return String(localized: "播放请求被拒绝（\(code)）")
        default: return String(localized: "没有返回播放地址")
        }
    }
}

/// The one way every platform's track turns into something playable, on both
/// iOS and macOS: the track's own platform, then imported sources and the
/// other platforms, then the platform's preview. Every step that fails leaves
/// a reason.
@MainActor
enum PlaybackSourceResolver {
    struct Official {
        var data: SongURLData?
        var error: Error?

        var isConnectivityFailure: Bool { error.map(ConnectivityFailure.matches) ?? false }
    }

    struct Resolution {
        var url: URL?
        /// The platform's answer, when its stream is the one to play.
        var data: SongURLData?
        var unblock: ResolvedAudioSource?
        var attemptedSources: Set<AudioSourceID> = []
        var failure: PlaybackFailure

        var isTrial: Bool { unblock == nil && data?.freeTrialInfo != nil }
    }

    /// Asks the track's own platform.
    static func official(_ track: Track) async -> Official {
        let settings = SettingsManager.shared
        do {
            return Official(data: try await NeteaseAPI.preferredSongURL(
                id: track.id, quality: settings.preferredPlaybackQuality,
                alwaysHighest: settings.alwaysHighestAudioQuality))
        } catch {
            CodaLogCollector.shared.error("playback-source-resolver", "官方音源解析失败 trackId=\(track.id) name=\(track.name) error=\(String(describing: error))")
            return Official(error: error)
        }
    }

    /// - Parameter official: the platform's answer when the caller already has
    ///   it; pass a failed one to go straight to the other sources.
    static func resolve(_ track: Track, official known: Official? = nil,
                        excluding excluded: Set<AudioSourceID> = [],
                        purpose: UnblockResolver.Purpose = .playback) async -> Resolution {
        sourceLog.info("音源解析开始 trackId=\(track.id) name=\(track.name) provider=\(track.provider.rawValue) purpose=\(String(describing: purpose))")
        CodaLogCollector.shared.notice("playback-source-resolver", "音源解析开始 trackId=\(track.id) name=\(track.name) provider=\(track.provider.rawValue)")

        // 全部走第三方音源，不再查询官方音源。
        let replacement = await UnblockResolver.resolve(
            track, quality: SettingsManager.shared.preferredPlaybackQuality,
            excluding: excluded, purpose: purpose)
        sourceLog.info("第三方音源解析完成 trackId=\(track.id) source=\(replacement.source?.id.rawValue ?? "nil") 尝试源数量=\(replacement.attemptedSources.count) 失败数量=\(replacement.failures.count)")
        CodaLogCollector.shared.notice("playback-source-resolver", "第三方音源解析完成 trackId=\(track.id) source=\(replacement.source?.id.rawValue ?? "nil") 尝试源数量=\(replacement.attemptedSources.count) 失败数量=\(replacement.failures.count)")
        for f in replacement.failures {
            sourceLog.warning("第三方音源失败 trackId=\(track.id) 源=\(f.source.rawValue) 原因=\(f.reason)")
            CodaLogCollector.shared.warning("playback-source-resolver", "第三方音源失败 trackId=\(track.id) 源=\(f.source.rawValue) 原因=\(f.reason)")
        }
        var failure = PlaybackFailure(platform: platformName(track), official: nil)
        failure.sources = replacement.failures
        if let source = replacement.source {
            sourceLog.info("音源解析使用第三方音源 trackId=\(track.id) 源=\(source.id.rawValue) 质量=\(source.quality?.rawValue ?? "nil")")
            CodaLogCollector.shared.notice("playback-source-resolver", "音源解析使用第三方音源 trackId=\(track.id) 源=\(source.id.rawValue) 质量=\(source.quality?.rawValue ?? "nil")")
            return Resolution(url: source.url, unblock: source,
                              attemptedSources: replacement.attemptedSources, failure: failure)
        }
        sourceLog.error("第三方音源均不可用，无可用音源 trackId=\(track.id)")
        CodaLogCollector.shared.error("playback-source-resolver", "第三方音源均不可用，无可用音源 trackId=\(track.id)")
        return Resolution(url: nil, data: nil,
                          attemptedSources: replacement.attemptedSources, failure: failure)
    }

    static func platformName(_ track: Track) -> String {
        (track.platformSong.flatMap { MusicProvider(rawValue: $0.source.rawValue) } ?? .netease).name
    }

    private static func reason(_ official: Official, url: URL?, track: Track) -> String? {
        if let error = official.error { return PlaybackFailure.describe(error) }
        if official.data?.freeTrialInfo != nil { return String(localized: "仅提供试听片段") }
        guard url == nil else { return nil }
        if let reason = track.playability(privilege: nil, isLoggedIn: AccountStore.shared.isLoggedIn,
                                          vipType: AccountStore.shared.vipType).reason { return reason }
        if track.platformSong == nil {
            return NeteaseRefusal.describe(code: official.data?.code, fee: official.data?.fee ?? 0)
        }
        return String(localized: "没有返回播放地址")
    }
}
