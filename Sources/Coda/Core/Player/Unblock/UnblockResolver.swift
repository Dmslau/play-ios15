import Foundation
import os.log

/// 音源解析决策日志，用于远程调试 VIP/试听片段切换问题。
private let sourceLog = Logger(subsystem: "wow.caicai.coda", category: "unblock-resolver")

/// Finds a full-length stream for a track its own platform will not play:
/// the user's imported sources first, then the other platforms in the
/// user's account order, with Qishui last. Lookups run in parallel, but the earliest source in that
/// order that succeeds always wins, so the result does not depend on timing.
enum UnblockResolver {
    enum Purpose {
        case playback
        /// Prefetch skips Qishui, which downloads the whole file up front.
        case prefetch
    }

    /// Why one source could not serve the song.
    struct Failure: Sendable, Equatable {
        let source: AudioSourceID
        let reason: String
    }

    struct Resolution {
        let source: ResolvedAudioSource?
        /// Sources that were tried and failed, plus the one returned.
        let attemptedSources: Set<AudioSourceID>
        /// One entry per source that failed, in the order they are preferred.
        var failures: [Failure] = []
    }


    static let sourceTimeout: TimeInterval = 3
    /// Imported scripts load, search and call their own servers in turn.
    static let importedTimeout: TimeInterval = 3
    /// How long a preferred source may keep a ready, less preferred one waiting.
    /// Qishui runs after the others and needs time to fetch and decrypt.
    static let qishuiTimeout: TimeInterval = 10

    private static let log = Logger(subsystem: "wow.caicai.coda", category: "audio-source")
    private static let parallelSources: [any UnblockSource] = [
        // 已全部走第三方自定义音源，不再查询网易/QQ/酷狗平台源
        CustomUnblockSource(),
    ]
    private static let lastSource: any UnblockSource = QishuiUnblockSource()

    static func resolve(
        _ track: Track,
        quality: AudioQuality,
        excluding excluded: Set<AudioSourceID> = [],
        purpose: Purpose = .playback
    ) async -> Resolution {
        sourceLog.info("UnblockResolver开始 trackId=\(track.id) name=\(track.name) 质量=\(quality.rawValue) 排除源=\(excluded.map { $0.rawValue }.joined(separator: ","))")

        let query = UnblockQuery(track: track)
        let origin = AudioSourceID(platform: query.origin)
        var usable: [any UnblockSource] = []
        for source in parallelSources where source.id != origin && !excluded.contains(source.id) {
            if await source.isAvailable() { usable.append(source) }
        }
        let ordered = await order(usable)

        var attempted = Set<AudioSourceID>()
        var failures: [Failure] = []
        if !ordered.isEmpty {
            let (winner, failed) = await race(ordered, query: query, quality: quality)
            failures = failed
            attempted.formUnion(failed.map(\.source))
            if let winner {
                attempted.insert(winner.id)
                return Resolution(source: winner, attemptedSources: attempted, failures: failures)
            }
        }

        guard purpose == .playback, lastSource.id != origin, !excluded.contains(lastSource.id),
              !Task.isCancelled, await lastSource.isAvailable()
        else { return Resolution(source: nil, attemptedSources: attempted, failures: failures) }
        attempted.insert(lastSource.id)
        switch await attempt(lastSource, query: query, quality: quality, timeout: qishuiTimeout) {
        case .found(let stream):
            return Resolution(source: ResolvedAudioSource(id: lastSource.id, stream: stream),
                              attemptedSources: attempted, failures: failures)
        case .failed(let reason):
            failures.append(.init(source: lastSource.id, reason: reason))
            return Resolution(source: nil, attemptedSources: attempted, failures: failures)
        }
    }

    /// The tiers the source serving a gray track offers, for the quality menu.
    static func qualityOptions(for track: Track, source id: AudioSourceID) async -> [AudioQualityOption] {
        guard let source = (parallelSources + [lastSource]).first(where: { $0.id == id }) else { return [] }
        let options = (try? await source.qualityOptions(UnblockQuery(track: track))) ?? []
        return AudioQualityOption.unified(options)
    }

    /// Imported sources first; then the platforms in the order the user
    /// arranged the accounts.
    private static func order(_ sources: [any UnblockSource]) async -> [any UnblockSource] {
        let platforms = await MainActor.run { AggregateMode.shared.order }
        return order(sources, platforms: platforms)
    }

    static func order(_ sources: [any UnblockSource], platforms: [MusicProvider]) -> [any UnblockSource] {
        func rank(_ source: any UnblockSource) -> Int {
            source.id.platform.flatMap(platforms.firstIndex(of:)) ?? platforms.count
        }
        let imported = sources.filter { $0.id.isImported }
        // Stable: sources the order does not rank keep their place after the ranked ones.
        let ranked = sources.filter { !$0.id.isImported }.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
        return imported + ranked
    }

    private enum Outcome: Sendable { case found(UnblockStream), failed(String) }
    private enum Event: Sendable { case finished(Int, Outcome) }

    static func race(
        _ sources: [any UnblockSource],
        query: UnblockQuery,
        quality: AudioQuality
    ) async -> (ResolvedAudioSource?, [Failure]) {
        sourceLog.info("UnblockResolver.race开始 source数量=\(sources.count) 质量=\(quality.rawValue) 歌曲ID=\(query.neteaseID?.description ?? "nil")")

        // 并发查询：所有源同时发起，超时4秒，哪个先返回就用哪个
        // 如果所有源都失败，最多重试3次
        let maxRetries = 3
        for attemptIdx in 0..<maxRetries {
            var result: (ResolvedAudioSource?, [Failure])?

            await withTaskGroup(of: Event.self) { group in
                for (index, source) in sources.enumerated() {
                    let timeout = source.id.isImported ? importedTimeout : sourceTimeout
                    group.addTask {
                        .finished(index, await attempt(source, query: query, quality: quality, timeout: timeout))
                    }
                }
                defer { group.cancelAll() }

                var outcomes: [Outcome?] = Array(repeating: nil, count: sources.count)
                var failures: [Failure] = []
                for await event in group {
                    switch event {
                    case .finished(let index, let outcome):
                        outcomes[index] = outcome
                        if case .failed(let reason) = outcome {
                            failures.append(.init(source: sources[index].id, reason: reason))
                        }
                    }
                    // 哪个源先返回有效结果就立即胜出，取消其余所有任务
                   for (index, outcome) in outcomes.enumerated() {
                       if case .found(let stream)? = outcome {
                           // 轻量级连接探测：确认音频URL真的可访问，避免查询成功但音频文件被墙
                           if await probePlayableURL(stream.url) {
                               result = (ResolvedAudioSource(id: sources[index].id, stream: stream), failures)
                               group.cancelAll()
                               return
                           } else {
                               failures.append(.init(source: sources[index].id, reason: String(localized: "音频地址不可访问")))
                           }
                       }
                   }
                    if !outcomes.contains(where: { $0 == nil }) { break }
                }
            }

            if result != nil {
                return result!
            }
            // 所有源都失败，重试
            if attemptIdx < maxRetries - 1 {
                continue
            }
        }

        return (nil, [])
    }


    /// One source's answer, with the reason when it has no stream.
    private static func attempt(
        _ source: any UnblockSource,
        query: UnblockQuery,
        quality: AudioQuality,
        timeout: TimeInterval
    ) async -> Outcome {
        // Imported scripts can be edited, replaced or recover at any time.
        let remembers = !source.id.isImported
        if remembers, let reason = await UnblockFailureMemory.shared.reason(source.id, query) { return .failed(reason) }
        do {
            let stream = try await withTimeout(timeout) { try await source.resolve(query, quality: quality) }
            guard let stream else { throw UnblockMiss.noMatch }
            return .found(stream)
        } catch {
            let reason = PlaybackFailure.describe(error)
            if !Task.isCancelled {
                if remembers, let miss = error as? UnblockMiss {
                    await UnblockFailureMemory.shared.remember(miss, source: source.id, query)
                }
                sourceLog.error("UnblockResolver尝试源失败 trackId=\(query.neteaseID?.description ?? "nil") 源=\(source.id.rawValue) 原因=\(reason)")
                log.error("source=\(source.id.rawValue, privacy: .public) operation=resolve error=\(reason, privacy: .public)")
            }
            return .failed(reason)
        }
    }

    /// 轻量级连接探测：对音频URL发 HEAD/Range 请求，确认文件可访问。
    /// 短超时，失败即返回 false，由上层继续尝试下一个源。
    static func probePlayableURL(_ url: URL, timeout: TimeInterval = 5) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        do {
            let (_, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return (200...299).contains(http.statusCode)
        } catch {
            return false
        }
    }

    struct TimeoutError: LocalizedError {
        var errorDescription: String? { String(localized: "查找超时") }
    }

    /// Returns at the deadline even when the operation ignores cancellation,
    /// e.g. while it waits for a shared script load or search.
    static func withTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let gate = TimeoutGate<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.start(continuation)
                let work = Task {
                    do { gate.finish(.success(try await operation())) }
                    catch { gate.finish(.failure(error)) }
                }
                let timer = Task {
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    gate.finish(.failure(TimeoutError()))
                }
                gate.own([work], timer)
            }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
    }

    private final class TimeoutGate<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var result: Result<T, Error>?
        private var work: [Task<Void, Never>] = []
        private var timer: Task<Void, Error>?

        func start(_ continuation: CheckedContinuation<T, Error>) {
            lock.lock()
            // Cancelled before it began.
            if let result { lock.unlock(); continuation.resume(with: result); return }
            self.continuation = continuation
            lock.unlock()
        }

        func own(_ work: [Task<Void, Never>], _ timer: Task<Void, Error>) {
            lock.lock()
            self.work = work
            self.timer = timer
            let done = result != nil
            lock.unlock()
            if done { work.forEach { $0.cancel() }; timer.cancel() }
        }

        func finish(_ value: Result<T, Error>) {
            lock.lock()
            guard result == nil else { lock.unlock(); return }
            result = value
            let waiting = continuation
            continuation = nil
            let tasks = work
            let timer = timer
            lock.unlock()
            tasks.forEach { $0.cancel() }
            timer?.cancel()
            waiting?.resume(with: value)
        }
    }
}

/// A source's definite answer that it cannot serve the song.
enum UnblockMiss: LocalizedError, Equatable {
    /// The platform has no copy of the same recording.
    case noMatch
    /// It has the recording but gave no full stream.
    case noStream(String)

    var errorDescription: String? {
        switch self {
        case .noMatch: return String(localized: "没有找到同一首歌")
        case .noStream(let reason): return reason
        }
    }

    /// Whether the platform has the song rarely changes; whether the account
    /// may play it can change at any moment.
    var lifetime: TimeInterval {
        switch self {
        case .noMatch: return 10 * 60
        case .noStream: return 60
        }
    }
}

/// Remembers, for a while, that a source has no copy of a song, so skipping
/// back and forth does not search every platform again.
actor UnblockFailureMemory {
    static let shared = UnblockFailureMemory()

    private struct Key: Hashable {
        let source: AudioSourceID
        let query: UnblockQuery
    }

    private var misses: [Key: (reason: String, expiry: Date)] = [:]

    func reason(_ source: AudioSourceID, _ query: UnblockQuery) -> String? {
        let key = Key(source: source, query: query)
        guard let miss = misses[key] else { return nil }
        if miss.expiry > Date() { return miss.reason }
        misses[key] = nil
        return nil
    }

    func remember(_ miss: UnblockMiss, source: AudioSourceID, _ query: UnblockQuery) {
        let now = Date()
        if misses.count > 500 { misses = misses.filter { $0.value.expiry > now } }
        misses[Key(source: source, query: query)] = (PlaybackFailure.describe(miss), now.addingTimeInterval(miss.lifetime))
    }

    func removeAll() {
        misses.removeAll()
    }
}


