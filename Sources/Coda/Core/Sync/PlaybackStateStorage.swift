import Foundation
import os

/// Keep the newest pending snapshot per file. A short coalescing window avoids
/// encoding intermediate seeks; the serial writer preserves in-flight ordering.
enum PlaybackStateStorage {
    private static let queue = DispatchQueue(label: "wow.caicai.coda.playback-state", qos: .utility)
    private static let log = Logger(subsystem: "wow.caicai.coda", category: "playback-state")
    private struct Pending {
        var snapshots: [URL: () throws -> Data] = [:]
        var scheduled = false
    }
    /// iOS 15 兼容替代：OSAllocatedUnfairLock 是 iOS 16+，改用 NSLock。
    private static let pendingLock = NSLock()
    private static var pending = Pending()

    static func save<T: Encodable>(_ state: T, to url: URL) {
        var schedule = false
        pendingLock.lock()
        pending.snapshots[url] = { try JSONEncoder().encode(state) }
        if !pending.scheduled {
            pending.scheduled = true
            schedule = true
        }
        pendingLock.unlock()
        if schedule {
            queue.asyncAfter(deadline: .now() + .milliseconds(150)) { writePending() }
        }
    }

    private static func writePending() {
        let snapshots: [URL: () throws -> Data]
        pendingLock.lock()
        snapshots = pending.snapshots
        pending.snapshots.removeAll(keepingCapacity: true)
        pending.scheduled = false
        pendingLock.unlock()
        for (url, encode) in snapshots {
            do {
                try encode().write(to: url, options: .atomic)
            } catch {
                log.error("Playback checkpoint write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Finish queued local writes before normal application termination.
    static func flush() {
        queue.sync { writePending() }
    }
}
