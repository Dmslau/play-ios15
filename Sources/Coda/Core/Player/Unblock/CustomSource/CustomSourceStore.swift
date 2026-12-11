import Foundation
import os.log

/// One imported LX Music custom-source script.
struct CustomSource: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var summary: String
    var version: String
    var author: String
    var homepage: String
    var script: String
    /// Where an online import came from, for re-downloading.
    var sourceURL: String?
    var isEnabled: Bool
    var importedAt: Date
    /// Platforms and tiers from the last successful load, shown before loading again.
    var capabilities: [String: [String]]?

    var info: [String: String] {
        ["name": name, "description": summary, "version": version, "author": author,
         "homepage": homepage, "rawScript": script]
    }
}

/// The user's imported audio sources: stored in Application Support, tried in
/// list order before the built-in platforms. Scripts are evaluated only when a
/// track needs them or the settings page is open.
@MainActor
public final class CustomSourceStore: ObservableObject {
    public static let shared = CustomSourceStore()

    enum Status: Equatable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    enum Latency: Equatable {
        case measuring
        case measured(milliseconds: Int)
        case failed(String)
    }

    enum ImportError: LocalizedError {
        case empty, tooLarge, notScript, invalidURL, download(Int, detail: String = "")

        var errorDescription: String? {
            switch self {
            case .empty: return String(localized: "文件为空")
            case .tooLarge: return String(localized: "脚本超过 5 MB")
            case .notScript: return String(localized: "不是有效的音源脚本")
            case .invalidURL: return String(localized: "请输入 http 或 https 链接")
            case .download(let status, let detail): return detail.isEmpty ? String(localized: "下载失败（HTTP \(status)）") : detail
            }
        }
    }

    static let maximumScriptSize = 5 * 1024 * 1024
    private static let log = Logger(subsystem: "wow.caicai.coda", category: "custom-source")

    @Published private(set) var sources: [CustomSource] = []
    @Published private(set) var statuses: [String: Status] = [:]
    @Published private(set) var updateNotices: [String: LXScriptRuntime.UpdateNotice] = [:]

    /// Last latency check of each loaded script; not stored.
    @Published private(set) var latencies: [String: Latency] = [:]

    private var measurements: [String: Task<Void, Never>] = [:]
    private var runtimes: [String: LXScriptRuntime] = [:]
    /// Finishes only once the runtime is registered, so every waiter can use it.
    private var loading: [String: (token: UUID, task: Task<LXScriptRuntime.Capabilities, Error>)] = [:]
    private let fileURL: URL

    /// 已订阅的 GitHub 音源仓库链接；每次更新会把仓库里全部 .js 文件作为音源导入。
    @Published var subscribedGitHubRepoURLs: [String] = [] {
        didSet {
            UserDefaults.standard.set(subscribedGitHubRepoURLs, forKey: "CodaCustomSourceSubscribedGitHubRepoURLs")
        }
    }
    /// 已订阅且启用自动更新的 GitHub 音源仓库链接；只有开启的仓库才会在更新时拉取。
    @Published var enabledGitHubRepoURLs: Set<String> = [] {
        didSet {
            UserDefaults.standard.set(Array(enabledGitHubRepoURLs), forKey: "CodaCustomSourceEnabledGitHubRepoURLs")
        }
    }

    /// 最后一次更新的结果提示，供设置页展示。
    @Published var lastUpdateResult: String?

    init(fileURL: URL = CodaDirectories.applicationSupport("CustomSources").appendingPathComponent("sources.json")) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([CustomSource].self, from: data) {
            sources = stored
        }
       restoreSubscribedGitHubRepoURLs()
        restoreEnabledGitHubRepoURLs()
        self.lastUpdateDate = UserDefaults.standard.object(forKey: "CodaCustomSourceLastUpdateDate") as? Date
   }

    var enabledSources: [CustomSource] { sources.filter(\.isEnabled) }
    var hasEnabledSources: Bool { sources.contains(where: \.isEnabled) }

    /// Last date the auto-update ran; stored so we can update once per day on launch.
    @Published var lastUpdateDate: Date? {
        didSet {
            if let d = lastUpdateDate {
                UserDefaults.standard.set(d, forKey: "CodaCustomSourceLastUpdateDate")
            } else {
                UserDefaults.standard.removeObject(forKey: "CodaCustomSourceLastUpdateDate")
            }
        }
    }

    /// Call once at app launch: if more than 24 hours have passed since the last
    /// update, re-fetch all subscribed preset URLs and enabled sources.
    public func checkAndUpdateOnLaunch() {
        let calendar = Calendar.current
        let shouldUpdate: Bool
        if let last = lastUpdateDate, let nextDay = calendar.date(byAdding: .day, value: 1, to: last) {
            shouldUpdate = Date() >= nextDay
        } else {
            shouldUpdate = true // never updated before
        }
        if shouldUpdate {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.updateAllSubscriptions()
                self.lastUpdateDate = Date()
            }
        }
    }

    /// Manually trigger an immediate update of all subscribed sources.
    func updateNow() async {
        await updateAllSubscriptions()
        lastUpdateDate = Date()
    }

    /// Re-fetch every enabled source that has a `sourceURL`, replacing the script
    /// in place (by name) while preserving its enabled/disabled state.
    func updateAllEnabledSources() async {
        let targets = enabledSources.filter { $0.sourceURL != nil && !$0.sourceURL!.isEmpty }
        guard !targets.isEmpty else { return }
        for source in targets {
            guard let urlString = source.sourceURL else { continue }
            do {
                let updated = try await importOnline(urlString)
                Self.log.info("Auto-update custom source succeeded: \(updated.name)")
            } catch {
                Self.log.error("Auto-update custom source failed \(source.name): \(error.localizedDescription)")
            }
        }
    }

    /// Update both user-imported sources (by sourceURL) and subscribed preset URLs.
    func updateAllSubscriptions() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.updateAllEnabledSources() }
            group.addTask { await self.updateGitHubRepoSubscriptions() }
        }
    }

    // MARK: - Import

    /// Imports a script file; an existing source with the same name is replaced.
    @discardableResult
    func importScript(_ data: Data, fileName: String, sourceURL: String? = nil) async throws -> CustomSource {
        CodaLogCollector.shared.notice("custom-source", "importScript fileName=\(fileName) dataBytes=\(data.count) sourceURL=\(sourceURL ?? "nil")")
        guard !data.isEmpty else { throw ImportError.empty }
        guard data.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw ImportError.notScript
        }
        let source = try upsert(script: text, fallbackName: (fileName as NSString).deletingPathExtension, sourceURL: sourceURL)
        _ = try? await capabilities(of: source.id)
        return source
    }

    /// Adds or replaces (by name) a source without loading it.
    @discardableResult
    private func upsert(script text: String, fallbackName: String, sourceURL: String?, isEnabled: Bool? = nil) throws -> CustomSource {
        guard !text.isEmpty else { throw ImportError.empty }
       guard text.utf8.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
      guard text.contains("lx") else { throw ImportError.notScript }
        let header = Self.header(of: text)
        let name = header["name"].flatMap { $0.isEmpty ? nil : $0 } ?? (fallbackName.isEmpty ? String(localized: "未命名音源") : fallbackName)
        let existing = sources.firstIndex { $0.name == String(name.prefix(48)) }
        let source = CustomSource(
            id: existing.map { sources[$0].id } ?? UUID().uuidString,
            name: String(name.prefix(48)),
            summary: String((header["description"] ?? "").prefix(200)),
            version: String((header["version"] ?? "").prefix(24)),
            author: String((header["author"] ?? "").prefix(48)),
            homepage: String((header["homepage"] ?? "").prefix(200)),
            script: text,
            sourceURL: sourceURL,
            isEnabled: isEnabled ?? existing.map { sources[$0].isEnabled } ?? true,
            importedAt: Date(),
            capabilities: nil)
        if let existing {
            sources[existing] = source
        } else {
            sources.append(source)
        }
        unload(source.id)
        save()
        return source
    }

    // MARK: - Clipboard

    private struct Export: Codable {
        struct Item: Codable {
            let name: String?
            let script: String
            let sourceURL: String?
            let isEnabled: Bool
        }
        var format = Self.formatName
        var version = 1
        let sources: [Item]
        static let formatName = "coda.custom-sources"
    }

    /// Every source, in order, with its script and on/off state.
    func exportData() throws -> String {
        let export = Export(sources: sources.map { .init(name: $0.name, script: $0.script, sourceURL: $0.sourceURL, isEnabled: $0.isEnabled) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(export), as: UTF8.self)
    }

    /// Imports an export from `exportData`, a single script, or download links
    /// (one per line). Returns how many sources were added or replaced.
    func importData(_ text: String) async throws -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ImportError.empty }
        if let data = trimmed.data(using: .utf8),
           let export = try? JSONDecoder().decode(Export.self, from: data), export.format == Export.formatName {
            var count = 0
            for item in export.sources {
                if (try? upsert(script: item.script, fallbackName: item.name ?? "", sourceURL: item.sourceURL, isEnabled: item.isEnabled)) != nil {
                    count += 1
                }
            }
            guard count > 0 else { throw ImportError.notScript }
            Task { await loadEnabled() }
            return count
        }
        let lines = trimmed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.allSatisfy({ $0.lowercased().hasPrefix("http://") || $0.lowercased().hasPrefix("https://") }) {
            var count = 0
            var lastError: Error?
            for line in lines {
                do { _ = try await importOnline(line); count += 1 } catch { lastError = error }
            }
            if count == 0, let lastError { throw lastError }
            return count
        }
        let source = try upsert(script: trimmed, fallbackName: "", sourceURL: nil)
        _ = try? await capabilities(of: source.id)
        return 1
    }

    func importOnline(_ address: String) async throws -> CustomSource {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
            CodaLogCollector.shared.notice("custom-source", "importOnline address=\(address)")
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw ImportError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ImportError.download(http.statusCode)
        }
return try await importScript(data, fileName: url.lastPathComponent, sourceURL: url.absoluteString)
    }

    /// Reads `@name`, `@version` and similar tags from the leading comment block.
    nonisolated static func header(of script: String) -> [String: String] {
        guard let start = script.range(of: "/*"), let end = script.range(of: "*/", range: start.upperBound..<script.endIndex),
              script[script.startIndex..<start.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return [:] }
        var fields: [String: String] = [:]
        for line in script[start.upperBound..<end.lowerBound].split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "* \t!"))
            guard trimmed.hasPrefix("@") else { continue }
            let parts = trimmed.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let key = parts.first, fields[String(key)] == nil else { continue }
            fields[String(key)] = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        }
        return fields
    }

    // MARK: - Editing

    func setEnabled(_ id: String, _ enabled: Bool) {
        CodaLogCollector.shared.notice("custom-source", "setEnabled id=\(id) enabled=\(enabled)")
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[index].isEnabled = enabled
        if !enabled { unload(id) }
        save()
        Task { await UnblockFailureMemory.shared.removeAll() }
    }

    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        sources.move(fromOffsets: offsets, toOffset: destination)
        save()
    }

    func remove(_ id: String) {
        CodaLogCollector.shared.notice("custom-source", "remove id=\(id)")
        unload(id)
        sources.removeAll { $0.id == id }
        statuses[id] = nil
        updateNotices[id] = nil
        save()
    }

    func reload(_ id: String) async {
        CodaLogCollector.shared.notice("custom-source", "reload id=\(id)")
        unload(id)
        _ = try? await capabilities(of: id)
    }

    /// Loads every enabled script so the settings page can show what each offers.
    func loadEnabled() async {
        await withTaskGroup(of: Void.self) { group in
            for source in enabledSources where runtimes[source.id] == nil && loading[source.id] == nil {
                group.addTask { _ = try? await self.capabilities(of: source.id) }
            }
        }
    }

    // MARK: - Latency

    var isMeasuringLatency: Bool { latencies.values.contains(.measuring) }

    /// Measures every enabled script. Only runs when the user asks: each check
    /// is a real request, which some services count against a quota.
    func measureLatencies() {
        for source in enabledSources { measureLatency(source.id) }
    }

    @discardableResult
    func measureLatency(_ id: String) -> Task<Void, Never>? {
        if let running = measurements[id] { return running }
        guard sources.contains(where: { $0.id == id && $0.isEnabled }) else { return nil }
        latencies[id] = .measuring
        let task = Task {
            let result: Latency
            do {
                let (runtime, capabilities) = try await runtime(for: id)
                result = .measured(milliseconds: try await CustomUnblockSource.measureLatency(runtime: runtime, capabilities: capabilities))
            } catch {
                result = .failed(PlaybackFailure.describe(error))
            }
            // Cancelled when the script was unloaded, so the result is stale.
            guard !Task.isCancelled else { return }
            measurements[id] = nil
            latencies[id] = result
        }
        measurements[id] = task
        return task
    }

    // MARK: - Runtimes

    /// The loaded runtime and its declared platforms, loading the script on first use.
    func runtime(for id: String) async throws -> (LXScriptRuntime, LXScriptRuntime.Capabilities) {
        let capabilities = try await capabilities(of: id)
        guard let runtime = runtimes[id] else { throw LXScriptRuntime.RuntimeError.notLoaded }
        return (runtime, capabilities)
    }

    @discardableResult
    private func capabilities(of id: String) async throws -> LXScriptRuntime.Capabilities {
        if let pending = loading[id] { return try await pending.task.value }
        guard let source = sources.first(where: { $0.id == id }) else { throw LXScriptRuntime.RuntimeError.notLoaded }
        if runtimes[id] != nil { return source.capabilities ?? [:] }

        let runtime = LXScriptRuntime(name: source.name)
        runtime.onUpdateNotice = { [weak self] notice in
            Task { @MainActor in self?.updateNotices[id] = notice }
        }
        statuses[id] = .loading
        let token = UUID()
        let task = Task { try await self.load(source, into: runtime, token: token) }
        loading[id] = (token, task)
        return try await task.value
    }

    private func load(_ source: CustomSource, into runtime: LXScriptRuntime, token: UUID) async throws -> LXScriptRuntime.Capabilities {
        let id = source.id
        do {
            let capabilities = try await runtime.load(script: source.script, info: source.info)
            // A newer import, reload or removal replaced this load while it ran.
            guard loading[id]?.token == token else { throw LXScriptRuntime.RuntimeError.notLoaded }
            loading[id] = nil
            runtimes[id] = runtime
            statuses[id] = capabilities.isEmpty ? .failed(String(localized: "脚本没有声明可用的平台")) : .ready
            if let index = sources.firstIndex(where: { $0.id == id }), sources[index].capabilities != capabilities {
                sources[index].capabilities = capabilities
                save()
            }
            return capabilities
        } catch {
            runtime.close()
            if loading[id]?.token == token {
                loading[id] = nil
                statuses[id] = .failed(error.localizedDescription)
            }
            Self.log.error("load script=\(source.name, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    private func unload(_ id: String) {
        measurements.removeValue(forKey: id)?.cancel()
        latencies[id] = nil
        loading[id]?.task.cancel()
        loading[id] = nil
        runtimes.removeValue(forKey: id)?.close()
        statuses[id] = .idle
        updateNotices[id] = nil
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(sources)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Self.log.error("save error=\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 获取 GitHub 仓库指定分支的文件树，返回全部 .js 文件的相对路径。
    /// 若 GitHub API 返回 403（速率限制），抛出提示用户换 IP 的错误。
    private func fetchGitHubJSTree(owner: String, repo: String, branch: String) async throws -> [String] {
        guard let apiURL = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/git/trees/\(branch)?recursive=1") else {
            throw ImportError.invalidURL
        }
        var request = URLRequest(url: apiURL, timeoutInterval: 60)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ImportError.download(0, detail: "获取 GitHub 文件树失败：无响应")
        }
        // 403 通常表示 API 速率限制，提示用户换 IP
        if http.statusCode == 403 {
            throw ImportError.download(403, detail: "GitHub API 速率限制（HTTP 403），请稍后再试或更换网络 IP 后重试")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ImportError.download(http.statusCode, detail: "获取 GitHub 文件树失败（HTTP \(http.statusCode)）")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tree = json["tree"] as? [[String: Any]] else {
            return []
        }
        return tree.compactMap { entry in
            guard entry["type"] as? String == "blob",
                  let path = entry["path"] as? String,
                  path.lowercased().hasSuffix(".js") else { return nil }
            return path
        }
    }

    /// 从 raw.githubusercontent.com 下载单个 .js 脚本并导入。
    private func importGitHubJS(owner: String, repo: String, branch: String, path: String, sourceURL: String) async throws -> Int {
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        guard let rawURL = URL(string: "https://raw.githubusercontent.com/\(owner)/\(repo)/\(branch)/\(encodedPath)") else {
            return 0
        }
        var request = URLRequest(url: rawURL, timeoutInterval: 60)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            return 0
        }
        let source = try await importScript(data, fileName: (path as NSString).lastPathComponent, sourceURL: sourceURL)
        if case .failed = statuses[source.id] {
            remove(source.id)
            return 0
        }
        return 1
    }

    /// 尝试多种方式导入 GitHub 音源仓库：
    /// 1. 先用 GitHub API 获取文件树，拿到全部 .js 路径
    /// 2. 再通过 raw.githubusercontent.com 逐个下载 .js 脚本
    /// 若 GitHub API 返回 403（速率限制），提示用户更换 IP。
    private func importGitHubRepo(_ repoURL: String) async throws -> (count: Int, details: [String]) {
        let trimmed = repoURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw ImportError.invalidURL }
       guard url.host?.lowercased() == "github.com" else { throw ImportError.invalidURL }
       let pathParts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
       guard pathParts.count >= 2 else { throw ImportError.invalidURL }
        let owner = pathParts[0]
        let repo = pathParts[1]
        // 先尝试常见分支
        var triedBranches: [String] = []
        var lastError: Error?
        var allDetails: [String] = []
        for branch in ["main", "master"] {
            triedBranches.append(branch)
            do {
                let result = try await importGitHubRepoFromBranch(owner: owner, repo: repo, branch: branch, sourceURL: trimmed)
                allDetails.append(contentsOf: result.details)
                if result.count > 0 { return result }
            } catch {
                lastError = error
                continue
            }
        }
        let detail = "尝试过分支：\(triedBranches.joined(separator: ","))，详情：\(allDetails.joined(separator: "; "))"
        throw lastError ?? ImportError.download(0, detail: detail)
    }

    /// 从指定分支获取文件树并逐个下载 .js 脚本导入。
    private func importGitHubRepoFromBranch(owner: String, repo: String, branch: String, sourceURL: String) async throws -> (count: Int, details: [String]) {
        let jsPaths = try await fetchGitHubJSTree(owner: owner, repo: repo, branch: branch)
        guard !jsPaths.isEmpty else {
            throw ImportError.download(0, detail: "分支 \(branch) 没有可导入的 .js 音源脚本")
        }
        var imported = 0
        var details: [String] = []
        for path in jsPaths {
            do {
                let count = try await importGitHubJS(owner: owner, repo: repo, branch: branch, path: path, sourceURL: sourceURL)
                imported += count
                if count > 0 {
                    details.append("\(path): 导入成功")
                }
            } catch {
                details.append("\(path): \(error.localizedDescription)")
            }
        }
        return (imported, details)
    }

    /// Toggle subscription to a GitHub audio-source repo.
    /// 恢复启用状态的 GitHub 音源仓库列表。
    private func restoreEnabledGitHubRepoURLs() {
        if let saved = UserDefaults.standard.stringArray(forKey: "CodaCustomSourceEnabledGitHubRepoURLs") {
            enabledGitHubRepoURLs = Set(saved)
        }
    }
    /// 设置某个 GitHub 音源仓库是否启用自动更新。
    func setRepoEnabled(_ url: String, enabled: Bool) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if enabled {
            enabledGitHubRepoURLs.insert(trimmed)
        } else {
            enabledGitHubRepoURLs.remove(trimmed)
        }
        save()
    }
    /// 某个 GitHub 音源仓库是否启用了自动更新。
    func isRepoEnabled(_ url: String) -> Bool {
        enabledGitHubRepoURLs.contains(url)
    }
    func toggleRepoSubscription(_ url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let index = subscribedGitHubRepoURLs.firstIndex(of: trimmed) {
            subscribedGitHubRepoURLs.remove(at: index)
            enabledGitHubRepoURLs.remove(trimmed)
        } else {
            subscribedGitHubRepoURLs.append(trimmed)
            enabledGitHubRepoURLs.insert(trimmed)
        }
        save()
    }

    /// Is the given GitHub repo currently subscribed?
    func isRepoSubscribed(_ url: String) -> Bool {
        subscribedGitHubRepoURLs.contains(url)
    }

    /// Restore the persisted list of subscribed GitHub repo URLs.
    private func restoreSubscribedGitHubRepoURLs() {
        if let saved = UserDefaults.standard.stringArray(forKey: "CodaCustomSourceSubscribedGitHubRepoURLs") {
            subscribedGitHubRepoURLs = saved
        }
    }

    /// 清空全部已导入的自定义音源（不可撤销）。
   func removeAll() {
       for id in sources.map(\.id) { unload(id) }
       sources.removeAll()
       statuses.removeAll()
       updateNotices.removeAll()
       latencies.removeAll()
       runtimes.removeAll()
       measurements.removeAll()
       loading.removeAll()
       save()
   }
   /// 更新所有已订阅的 GitHub 音源仓库
   func updateGitHubRepoSubscriptions() async {
       // 只更新既订阅又启用自动更新的仓库
        // 如果用户从未显式设置启用状态（enabledGitHubRepoURLs 为空），就处理所有已订阅的仓库（向后兼容）
        // 只有启用的仓库才会被更新；如果没有任何启用的仓库，就不更新
        guard !enabledGitHubRepoURLs.isEmpty else { return }
        let urls = subscribedGitHubRepoURLs.filter { enabledGitHubRepoURLs.contains($0) }
       guard !urls.isEmpty else { return }
        var totalImported = 0
        var allDetails: [String] = []
        var lastError: Error?
        for url in urls {
            do {
                let result = try await importGitHubRepo(url)
                totalImported += result.count
                allDetails.append(contentsOf: result.details)
            } catch {
                lastError = error
                // 403 是 GitHub API 速率限制，换分支也无效，直接停止重试
                if let downloadError = error as? ImportError, case .download(403, _) = downloadError {
                    lastError = error
                    break
                }
                allDetails.append("\(url): \(error.localizedDescription)")
            }
        }
        let summary = "导入完成：共 \(totalImported) 个音源"
        lastUpdateResult = allDetails.isEmpty ? summary : "\(summary)\n详情：\(allDetails.joined(separator: "; "))"
        if let lastError {
            Self.log.error("updateGitHubRepoSubscriptions error: \(lastError.localizedDescription)")
        }
    }

}

