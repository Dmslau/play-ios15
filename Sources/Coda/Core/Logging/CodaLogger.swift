import Foundation

/// Coda 专用日志模块：与 Apple os.Logger 并行，不冲突。
/// 输出到控制台 + 本地文件，异步批量上传到局域网接收服务（scripts/log_server.py）。
///
/// 使用方式：
///   CodaLogger.shared.info("加载音源完成")
///   CodaLogger.shared.error("网络请求失败", error: error)
///   CodaLogger.shared.remoteUploadURL = "http://192.168.1.100:8080/logs"
///   CodaLogger.shared.isRemoteUploadEnabled = true
public final class CodaLogger {
    public static let shared = CodaLogger()

    public enum Level: String, CaseIterable, Comparable {
        case debug = "DEBUG"
        case info = "INFO"
        case warning = "WARNING"
        case error = "ERROR"

        public static func < (lhs: Level, rhs: Level) -> Bool {
            Self.allCases.firstIndex(of: lhs)! < Self.allCases.firstIndex(of: rhs)!
        }
    }

    private let queue = DispatchQueue(label: "coda.logger", qos: .utility)
    private let fileManager = FileManager.default
    private let logFileURL: URL
    private var pendingLogs: [LogEntry] = []
    private let maxPendingLogs = 50

    /// 是否启用远程上传（默认关闭）
    public var isRemoteUploadEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "coda.logger.remoteUploadEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "coda.logger.remoteUploadEnabled") }
    }

    /// 局域网接收服务地址，例如 http://192.168.1.100:8080/logs
    public var remoteUploadURL: String? {
        get { UserDefaults.standard.string(forKey: "coda.logger.remoteUploadURL") }
        set { UserDefaults.standard.set(newValue, forKey: "coda.logger.remoteUploadURL") }
    }

    private struct LogEntry: Codable, Equatable {
        let timestamp: Date
        let level: Level
        let message: String
        let file: String
        let line: Int
        let function: String
    }

    private init() {
        let supportDir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let logDir = supportDir.appendingPathComponent("Logs", isDirectory: true)
        try? fileManager.createDirectory(at: logDir, withIntermediateDirectories: true)
        logFileURL = logDir.appendingPathComponent("coda.log")

        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.uploadLogs()
        }
    }

    public func debug(_ message: String, file: String = #filePath, line: Int = #line, function: String = #function) {
        log(.debug, message, file: file, line: line, function: function)
    }

    public func info(_ message: String, file: String = #filePath, line: Int = #line, function: String = #function) {
        log(.info, message, file: file, line: line, function: function)
    }

    public func warning(_ message: String, file: String = #filePath, line: Int = #line, function: String = #function) {
        log(.warning, message, file: file, line: line, function: function)
    }

    public func error(_ message: String, file: String = #filePath, line: Int = #line, function: String = #function) {
        log(.error, message, file: file, line: line, function: function)
    }

    public func error(_ error: Error, file: String = #filePath, line: Int = #line, function: String = #function) {
        log(.error, String(describing: error), file: file, line: line, function: function)
    }

    private func log(_ level: Level, _ message: String, file: String, line: Int, function: String) {
        let sanitized = sanitize(message)
        let entry = LogEntry(
            timestamp: Date(),
            level: level,
            message: sanitized,
            file: (file as NSString).lastPathComponent,
            line: line,
            function: function
        )

        queue.async { [weak self] in
            guard let self = self else { return }

            let ts = Self.timestampFormatter.string(from: entry.timestamp)
            print("[\(ts)] [\(level.rawValue)] \(entry.file):\(entry.line) \(entry.function) - \(sanitized)")

            self.appendToFile(entry: entry)

            self.pendingLogs.append(entry)
            if self.pendingLogs.count >= self.maxPendingLogs {
                self.uploadLogs()
            }
        }
    }

    private func appendToFile(entry: LogEntry) {
        let ts = Self.timestampFormatter.string(from: entry.timestamp)
        let line = "\(ts) [\(entry.level.rawValue)] \(entry.file):\(entry.line) \(entry.function) - \(entry.message)\n"
        guard let data = line.data(using: .utf8) else { return }

        if fileManager.fileExists(atPath: logFileURL.path) {
            if let handle = try? FileHandle(forWritingTo: logFileURL) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            }
        } else {
            try? data.write(to: logFileURL)
        }
    }

    public func uploadLogs() {
        guard isRemoteUploadEnabled, let urlString = remoteUploadURL, let url = URL(string: urlString) else { return }

        queue.async { [weak self] in
            guard let self = self, !self.pendingLogs.isEmpty else { return }
            let logs = self.pendingLogs
            self.pendingLogs.removeAll()

            Task { [weak self] in
                await self?.sendLogs(logs, to: url)
            }
        }
    }

    private func sendLogs(_ logs: [LogEntry], to url: URL) async {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10

        #if os(iOS)
        let device = UIDevice.current.name
        let osInfo = UIDevice.current.systemName + " " + UIDevice.current.systemVersion
        #else
        let device = ProcessInfo.processInfo.hostName
        let osInfo = ProcessInfo.processInfo.operatingSystemVersionString
        #endif

        let payload: [String: Any] = [
            "device": device,
            "os": osInfo,
            "logs": logs.map { [
                "timestamp": ISO8601DateFormatter.string(from: $0.timestamp, timeZone: TimeZone.current, formatOptions: [.withInternetDateTime]),
                "level": $0.level.rawValue,
                "message": $0.message,
                "file": $0.file,
                "line": $0.line,
                "function": $0.function
            ]}
        ]

        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                return
            }
        } catch {
        }

        queue.async { [weak self] in
            self?.pendingLogs.insert(contentsOf: logs, at: 0)
        }
    }

    private func sanitize(_ message: String) -> String {
        var result = message
        let patterns = [
            "token", "password", "secret", "apikey", "api_key",
            "Authorization", "access_token", "refresh_token", "client_secret"
        ]
        for key in patterns {
            result = result.replacingOccurrences(of: key, with: "***", options: .caseInsensitive)
        }
        return result
    }

    private static let timestampFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
