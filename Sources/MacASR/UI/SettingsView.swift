import SwiftUI
import MacASRCore

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsTab()
                .tabItem { Label("通用", systemImage: "gearshape") }
            CredentialsTab()
                .tabItem { Label("凭证", systemImage: "key") }
            CorrectionsTab()
                .tabItem { Label("纠错集", systemImage: "text.badge.checkmark") }
        }
        .frame(width: 520, height: 480)
    }
}

// MARK: - 通用

struct GeneralSettingsTab: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var state: AppState

    var body: some View {
        Form {
            Section("快捷键") {
                HStack {
                    Text("开始 / 结束听写")
                    Spacer()
                    HotkeyRecorderView()
                }
                Text("录音过程中按 ⎋ 可取消")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("行为") {
                Toggle("结束后用大模型纠错", isOn: $settings.llmEnabled)
                Toggle("纠错后自动替换已上屏文字", isOn: $settings.autoReplace)
                    .disabled(!settings.llmEnabled)
                Toggle("开始 / 结束提示音", isOn: $settings.soundEnabled)
                Toggle("开机自启", isOn: $settings.launchAtLogin)
                Picker("最长录音时间", selection: $settings.maxRecordSeconds) {
                    Text("1 分钟").tag(60)
                    Text("3 分钟").tag(180)
                    Text("5 分钟").tag(300)
                    Text("10 分钟").tag(600)
                }
            }

            Section("说明") {
                Text("光标在输入框内：识别文字实时打进输入框；否则自动放进剪贴板。文字注入需要在 系统设置 → 隐私与安全性 → 辅助功能 里勾选 MacASR。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 凭证

struct CredentialsTab: View {
    @EnvironmentObject var settings: AppSettings

    @State private var asrTestResult: TestResult?
    @State private var arkTestResult: TestResult?

    enum TestResult: Equatable {
        case testing
        case ok(String)
        case failed(String)
    }

    var body: some View {
        Form {
            Section("火山引擎 · 流式语音识别") {
                SecureField("API Key", text: $settings.asrAPIKey)
                TextField("App ID（API Key 鉴权可留空）", text: $settings.asrAppID)
                SecureField("Access Token（传统鉴权用）", text: $settings.asrAccessToken)
                TextField("Resource ID", text: $settings.asrResourceID)
                testRow(result: asrTestResult) { await testASR() }
            }

            Section("火山方舟 · 大模型纠错") {
                SecureField("Ark API Key", text: $settings.arkAPIKey)
                TextField("模型", text: $settings.arkModel)
                testRow(result: arkTestResult) { await testArk() }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func testRow(result: TestResult?, action: @escaping () async -> Void) -> some View {
        HStack {
            Button("测试连接") { Task { await action() } }
                .disabled(result == .testing)
            Spacer()
            switch result {
            case .testing:
                ProgressView().controlSize(.small)
            case .ok(let message):
                Label(message, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.caption)
            case .failed(let message):
                Label(message, systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red).font(.caption).lineLimit(2)
            case nil:
                EmptyView()
            }
        }
    }

    private func testASR() async {
        asrTestResult = .testing
        let client = VolcASRClient(config: VolcASRConfig(
            apiKey: settings.asrAPIKey,
            appID: settings.asrAppID,
            accessToken: settings.asrAccessToken,
            resourceID: settings.asrResourceID))
        do {
            try await client.start()
            // 送 200ms 静音再收尾，验证全链路
            client.send(audio: Data(count: AudioCapture.chunkBytes))
            try await client.finish()
            asrTestResult = .ok("连接成功")
        } catch {
            client.cancel()
            asrTestResult = .failed(error.localizedDescription)
        }
    }

    private func testArk() async {
        arkTestResult = .testing
        let ark = ArkClient(config: ArkConfig(apiKey: settings.arkAPIKey, model: settings.arkModel))
        do {
            _ = try await ark.correct("测试链接。", glossary: "「链接」应为「连接」")
            arkTestResult = .ok("连接成功")
        } catch {
            arkTestResult = .failed(error.localizedDescription)
        }
    }
}

// MARK: - 纠错集

struct CorrectionsTab: View {
    @EnvironmentObject var corrections: CorrectionStore
    @State private var selection: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("识别结果里出现「错词」会立即替换为「正词」；这份词表也会喂给大模型做终稿纠错。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Table($corrections.rules, selection: $selection) {
                TableColumn("错词") { $rule in
                    TextField("识别出的错词", text: $rule.wrong)
                }
                TableColumn("正词") { $rule in
                    TextField("应替换为", text: $rule.right)
                }
                TableColumn("启用") { $rule in
                    Toggle("", isOn: $rule.enabled).labelsHidden()
                }
                .width(40)
            }

            HStack(spacing: 12) {
                Button {
                    let rule = CorrectionRule(wrong: "", right: "")
                    corrections.rules.append(rule)
                    selection = rule.id
                } label: {
                    Image(systemName: "plus")
                }
                Button {
                    if let selection {
                        corrections.rules.removeAll { $0.id == selection }
                    }
                    selection = nil
                } label: {
                    Image(systemName: "minus")
                }
                .disabled(selection == nil)
                Spacer()
                Text("\(corrections.rules.count) 条规则")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding()
    }
}
