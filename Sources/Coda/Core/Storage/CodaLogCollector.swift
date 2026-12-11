import Foundation
import os.log

/// 收集应用内关键诊断日志，写入应用沙盒文件，以便在设置页导出分享。
///
/// 日志只记录非敏感信息（URL、状态码、错误类型、生命周期节点），
/// 不记录 cookie、token、用户名、密码等账户凭据。
@MainActor
final class CodaLogCollector: ObservableObject {
    static let shared = CodaLogCollector()
    @Published private(set) var entries: [LogEntry] = []
    private let queue = DispatchQueue(label: "wow.caicai.coda.log-collector", qos: .utility)
    private let maxEntries = 500
    private let logURL: URL

    struct LogEntry: Codable, Identifiable {
        let id = UUID()
        let timestamp: Date
        let level: String
        let category: String
        let message: String
    }

    private init() {
        let support = CodaDirectories.applicationSupport("Diagnostics")
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        self.logURL = support.appendingPathComponent("coda-diagnostics.jsonl")
        loadExisting()
    }

    private func loadExisting() {
        guard let data = try? Data(contentsOf: logURL) else { return }
        var loaded: [LogEntry] = []
        for line in String(data: data, encoding: .utf8)?.split(separator: "\n") ?? [] {
            if let lineData = line.data(using: .utf8),
               let entry = try? JSONDecoder().decode(LogEntry.self, from: lineData) {
                loaded.append(entry)
            }
        }
        entries = loaded
    }

    /// 追加一条日志。同时也输出到 os.log，供 Xcode 设备控制台查看。
    func add(_ level: String, _ category: String, _ message: String) {
        let entry = LogEntry(timestamp: Date(), level: level, category: category, message: message)
        queue.async { [weak self] in
            self?.entries.append(entry)
            if self?.entries.count ?? 0 > self?.maxEntries ?? 0 {
                self?.entries = Array((self?.entries.suffix(self?.maxEntries ?? 0))!)
            }
            self?.appendToFile(entry)
        }
        // 同时输出到 os.log，供系统控制台查看
        let osMessage = "[\(category)] \(message)"
        switch level {
        case "error": Self.log.error("\(osMessage, privacy: .public)")
        case "warning": Self.log.warning("\(osMessage, privacy: .public)")
        case "notice": Self.log.notice("\(osMessage, privacy: .public)")
        default: Self.log.info("\(osMessage, privacy: .public)")
        }
    }

    private func appendToFile(_ entry: LogEntry) {
        guard let line = try? JSONEncoder().encode(entry),
              var json = String(data: line, encoding: .utf8) else { return }
        json += "\n"
        if let data = json.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logURL.path) {
                if let handle = try? FileHandle(forWritingTo: logURL) {
                    handle.seekToEndOfFile()
                    handle.write(data)
                    handle.closeFile()
                }
            } else {
                try? data.write(to: logURL, options: .atomic)
            }
        }
    }

    /// 导出日志到临时文件，返回文件 URL，供 UIActivityViewController 分享。
    func export() -> URL? {
        var snapshot: [LogEntry] = []
        queue.sync { snapshot = entries }
        guard !snapshot.isEmpty else { return nil }
        let lines = snapshot.compactMap { entry -> String? in
            guard let data = try? JSONEncoder().encode(entry) else { return nil }
            return String(data: data, encoding: .utf8)
        }.joined(separator: "\n")
        let fileName = "Coda-Diagnostics-\(Int(Date().timeIntervalSince1970)).jsonl"
        let exportURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try? lines.data(using: .utf8)?.write(to: exportURL, options: .atomic)
        return exportURL
    }

    func clear() {
        queue.async { [weak self] in
            self?.entries.removeAll()
            try? FileManager.default.removeItem(at: self?.logURL ?? URL(fileURLWithPath: ""))
        }
    }

    private static let log = Logger(subsystem: "wow.caicai.coda", category: "log-collector")
}

// MARK: - 便捷调用

extension CodaLogCollector {
    func notice(_ category: String, _ message: String) { add("notice", category, message) }
    func info(_ category: String, _ message: String) { add("info", category, message) }
    func warning(_ category: String, _ message: String) { add("warning", category, message) }
    func error(_ category: String, _ message: String) { add("error", category, message) }
}
