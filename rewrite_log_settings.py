with open("Sources/Coda/Features/Pages/SettingsView.swift", "r", encoding="utf-8") as f:
    content = f.read()

# 1. 替换日志 Section
old_section = '''        #if os(iOS)
        Section("日志与调试") {
            Toggle(isOn: Binding(
                get: { CodaLogger.shared.isRemoteUploadEnabled },
                set: { CodaLogger.shared.isRemoteUploadEnabled = $0 }
            )) {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("远程上传日志")
                    Text("将运行日志上传到电脑上的局域网日志接收服务")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("远程上传日志")

            HStack {
                Text("发送地址")
                Spacer()
                TextField("http://192.168.x.x:8080/logs", text: Binding(
                    get: { CodaLogger.shared.remoteUploadURL ?? "" },
                    set: { CodaLogger.shared.remoteUploadURL = $0.isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
                .autocapitalization(.none)
                .disableAutocorrection(true)
            }
            Button {
                Task {
                    await uploadLogsWithFeedback()
                }
            } label: {
                Label("立即发送", systemImage: "arrow.up.circle")
            }
            .accessibilityLabel("立即发送日志")
        }
        #endif'''

new_section = '''        #if os(iOS)
        Section("日志与调试") {
            HStack {
                Text("发送地址")
                Spacer()
                TextField("http://192.168.x.x:8080/logs", text: Binding(
                    get: { CodaLogger.shared.remoteUploadURL ?? "" },
                    set: { CodaLogger.shared.remoteUploadURL = $0.isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
                .autocapitalization(.none)
                .disableAutocorrection(true)
            }
            Button {
                Task {
                    await uploadLogsWithFeedback()
                }
            } label: {
                Label("立即发送", systemImage: "arrow.up.circle")
            }
            .accessibilityLabel("立即发送日志")

            Button {
                CodaLogger.shared.clearLogs()
                uploadMessage = "日志已清空"
                uploadAlert = true
            } label: {
                Label("清空日志", systemImage: "trash")
            }
            .accessibilityLabel("清空本地日志")
        }
        #endif'''

if old_section in content:
    content = content.replace(old_section, new_section)
    print("Section replaced!")
else:
    print("Section pattern not found, trying fuzzy match...")
    # 尝试更宽松的匹配
    import re
    # 找到 Section("日志与调试") { 到对应的 #endif
    s_idx = content.find('Section("日志与调试") {')
    if s_idx >= 0:
        e_idx = content.find("\n        #endif", s_idx)
        if e_idx >= 0:
            e_idx += len("\n        #endif")
            print(f"Found section at {s_idx}-{e_idx}")
            print(repr(content[s_idx:e_idx]))
