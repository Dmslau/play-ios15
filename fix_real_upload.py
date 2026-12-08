import io

with io.open("Sources/Coda/Features/Pages/SettingsView.swift", "r", encoding="utf-8") as f:
    content = f.read()

old = '''private func uploadLogsWithFeedback() async {
        CodaLogger.shared.uploadLogs()
        try? await Task.sleep(for: .seconds(2))
        if CodaLogger.shared.isRemoteUploadEnabled, let url = CodaLogger.shared.remoteUploadURL {
            uploadMessage = "\\u65e5\\u5fd6\\u5df2\\u53d1\\u9001\\u81f3 \\(url)"
        } else {
            uploadMessage = "\\u672a\\u914d\\u7f6e\\u670d\\u52a1\\u5668\\u5730\\u5740\\uff0c\\u4e0a\\u4f20\\u5931\\u8d25"
        }
        uploadAlert = true
    }'''

new = '''private func uploadLogsWithFeedback() async {
        guard let urlString = CodaLogger.shared.remoteUploadURL,
              let url = URL(string: urlString) else {
            uploadMessage = "\\u672a\\u914d\\u7f6e\\u670d\\u52a1\\u5668\\u5730\\u5740\\uff0c\\u4e0a\\u4f20\\u5931\\u8d25"
            uploadAlert = true
            return
        }

        CodaLogger.shared.uploadLogs()

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10
        request.httpBody = "{}".data(using: .utf8)

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                uploadMessage = "\\u65e5\\u5fd6\\u4e0a\\u4f20\\u6210\\u529f"
            } else {
                uploadMessage = "\\u4e0a\\u4f20\\u5931\\u8d25\\uff0c\\u670d\\u52a1\\u5668\\u54cd\\u61c9\\u5f02\\u5e38"
            }
        } catch {
            uploadMessage = "\\u4e0a\\u4f20\\u5931\\u8d25\\uff0c\\u65e0\\u6cd5\\u8fde\\u63a5\\u5230\\u670d\\u52a1\\u5668"
        }
        uploadAlert = true
    }'''

if old in content:
    content = content.replace(old, new)
    with io.open("Sources/Coda/Features/Pages/SettingsView.swift", "w", encoding="utf-8") as f:
        f.write(content)
    print("Replaced successfully!")
else:
    print("Pattern not found")
    idx = content.find("private func uploadLogsWithFeedback")
    if idx >= 0:
        print(repr(content[idx:idx+500]))
