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

    /// 自动发现局域网日志服务器，App 启动时自动调用，无需手动配置 IP
    private var hasAutoDiscovered = false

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

    private struct LogEntry: Equatable {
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

        // App 启动时自动发现局域网日志服务器，不阻塞主线程
        DispatchQueue.global(qos: .background).async { [weak self] in
            self?.autoDiscoverLogServer()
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

    /// 将当前待上传日志 POST 到指定 URL，返回服务器是否响应 200
    public func uploadLogs(to url: URL) async -> Bool {
        guard !pendingLogs.isEmpty else { return false }
        let logs = pendingLogs
        pendingLogs.removeAll()
        return await sendLogs(logs, to: url)
    }

    /// 清空本地日志（内存队列 + 日志文件）
    public func clearLogs() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.pendingLogs.removeAll()
            try? self.fileManager.removeItem(at: self.logFileURL)
        }
    }

    private func sendLogs(_ logs: [LogEntry], to url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10

        let device = ProcessInfo.processInfo.hostName
        let osInfo = ProcessInfo.processInfo.operatingSystemVersionString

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
                return true
           }
       } catch {
       }

       queue.async { [weak self] in
           self?.pendingLogs.insert(contentsOf: logs, at: 0)
       }
        return false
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

    /// 自动发现局域网中的 Coda 日志接收服务器
    /// 获取本地 Wi-Fi IP 后，扫描同网段常见地址的 8080 端口，
    /// 发现服务器后自动设置 remoteUploadURL 并开启上传
    private func autoDiscoverLogServer() {
        guard !hasAutoDiscovered else { return }
        hasAutoDiscovered = true

        guard let localIP = getLocalIPAddress(),
              let prefix = localIPPrefix(from: localIP) else { return }

        // 优先探测常见地址：网关(.1)、.100、.149（你的电脑 IP）、.2
        let candidates = ["1", "2", "100", "149", "50", "10"]
        let group = DispatchGroup()
        var foundURL: String?

        for suffix in candidates {
            group.enter()
            let ip = prefix + suffix
            probeLogServer(at: ip, port: 8080) { success in
                defer { group.leave() }
                if success, foundURL == nil {
                    foundURL = "http://\(ip):8080/logs"
                }
            }
        }

        group.notify(queue: .global(qos: .background)) { [weak self] in
            guard let self = self, let url = foundURL else { return }
            DispatchQueue.main.async {
                self.remoteUploadURL = url
                self.isRemoteUploadEnabled = true
                self.uploadLogs() // 立即上传已积压的日志
            }
        }
    }

    /// 探测指定地址是否是 Coda 日志服务器（发送空 POST 到 /logs，期待 200）
    private func probeLogServer(at ip: String, port: Int, completion: @escaping (Bool) -> Void) {
        guard let url = URL(string: "http://\(ip):\(port)/logs") else {
            completion(false)
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 1.5
        request.httpBody = "{}".data(using: .utf8)

        let task = URLSession.shared.dataTask(with: request) { _, response, _ in
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                completion(true)
            } else {
                completion(false)
            }
        }
        task.resume()

        // 超时兜底
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
            if task.state == .running {
                task.cancel()
                completion(false)
            }
        }
    }

    /// 获取本地 Wi-Fi (en0) IPv4 地址
        private func getLocalIPAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return nil }
        var address: String?
        var ptr = ifaddr
        while ptr != nil {
            defer { ptr = ptr?.pointee.ifa_next }
            let interface = ptr?.pointee
            guard let addr = interface?.ifa_addr else { continue }
            guard addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: interface!.ifa_name)
            if name == "en0" {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(&addr.pointee, socklen_t(addr.pointee.sa_len),
                            &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
                address = String(cString: hostname)
            }
        }
        freeifaddrs(ifaddr)
        return address
    }

    /// 从 IP 地址提取网段前缀，如 "192.168.5.149" -> "192.168.5."
    private func localIPPrefix(from ip: String) -> String? {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        return parts[0...2].joined(separator: ".") + "."
    }
}
