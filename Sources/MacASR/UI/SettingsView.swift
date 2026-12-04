import SwiftUI
import AppKit
import MacASRCore

struct SettingsView: View {
    enum Tab: Hashable {
        case general, credentials, corrections
    }

    /// 自检要直接打开凭证页
    @State var selection: Tab = .general

    var body: some View {
        TabView(selection: $selection) {
            GeneralSettingsTab()
                .tabItem { Label("通用", systemImage: "gearshape") }
                .tag(Tab.general)
            CredentialsTab()
                .tabItem { Label("凭证", systemImage: "key") }
                .tag(Tab.credentials)
            CorrectionsTab()
                .tabItem { Label("纠错集", systemImage: "text.badge.checkmark") }
                .tag(Tab.corrections)
        }
        .frame(width: 560, height: 520)
    }
}

// MARK: - 可粘贴的密钥输入框

/// 密钥输入框：默认打码，能一键显示，也能直接从剪贴板粘（不依赖 ⌘V）
struct SecretField: View {
    let placeholder: String
    @Binding var text: String
    /// 自动化测试靠它定位到具体输入框
    var identifier: String

    @State private var revealed = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if revealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier(identifier)
            .focused($focused)

            Button {
                // 切换显示会换掉整个输入框视图，焦点会掉回窗口，得手动还回去
                let wasFocused = focused
                revealed.toggle()
                if wasFocused {
                    DispatchQueue.main.async { focused = true }
                }
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
            }
            .buttonStyle(.borderless)
            .help(revealed ? "隐藏" : "显示")

            Button {
                pasteFromClipboard()
            } label: {
                Image(systemName: "doc.on.clipboard")
            }
            .buttonStyle(.borderless)
            .help("从剪贴板粘贴")
        }
    }

    /// 不走键盘的兜底粘贴通道
    func pasteFromClipboard() {
        guard let clipboard = NSPasteboard.general.string(forType: .string) else { return }
        text = clipboard.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 通用

struct GeneralSettingsTab: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var state: AppState

    var body: some View {
        Form {
            Section("快捷键") {
                LabeledContent("开始 / 结束听写") {
                    HotkeyRecorderView()
                }
                if state.hotkeyUnavailable {
                    Label("这个组合注册失败，多半被系统或别的 App 占了，换一个",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text("点按钮后直接按新组合键；普通键要带 ⌃⌥⇧⌘，F1–F20 可以裸用，⎋ 放弃。录音过程中按 ⎋ 取消。")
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
    @State private var llmTestResult: TestResult?

    enum TestResult: Equatable {
        case testing
        case ok(String)
        case failed(String)
    }

    private static let resourcePresets = [
        ("豆包 2.0 · 小时版", "volc.seedasr.sauc.duration"),
        ("豆包 2.0 · 并发版", "volc.seedasr.sauc.concurrent"),
        ("豆包 1.0 · 小时版", "volc.bigasr.sauc.duration"),
        ("豆包 1.0 · 并发版", "volc.bigasr.sauc.concurrent"),
    ]

    var body: some View {
        Form {
            Section("火山引擎 · 流式语音识别") {
                LabeledContent("API Key") {
                    SecretField(placeholder: "火山语音 API Key",
                                text: $settings.asrAPIKey,
                                identifier: "asrAPIKey")
                }
                LabeledContent("Resource ID") {
                    HStack(spacing: 6) {
                        TextField("volc.seedasr.sauc.duration", text: $settings.asrResourceID)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("asrResourceID")
                        Menu {
                            ForEach(Self.resourcePresets, id: \.1) { name, value in
                                Button(name) { settings.asrResourceID = value }
                            }
                        } label: {
                            Image(systemName: "list.bullet")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }
                Text("新版控制台「API Key 管理」里创建，单头 X-Api-Key 鉴权。")
                    .font(.caption).foregroundStyle(.secondary)
                testRow(result: asrTestResult) { await testASR() }
            }

            Section("大模型纠错 · OpenAI 兼容接口") {
                LabeledContent("API Key") {
                    SecretField(placeholder: "sk-…",
                                text: $settings.llmAPIKey,
                                identifier: "llmAPIKey")
                }
                LabeledContent("Base URL") {
                    HStack(spacing: 6) {
                        TextField(AppSettings.defaultLLMBaseURL, text: $settings.llmBaseURL)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("llmBaseURL")
                        Button("默认") { settings.llmBaseURL = AppSettings.defaultLLMBaseURL }
                            .buttonStyle(.borderless)
                    }
                }
                LabeledContent("模型名") {
                    TextField(AppSettings.defaultLLMModel, text: $settings.llmModel)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("llmModel")
                }
                Toggle("发送 thinking: disabled", isOn: $settings.llmDisableThinking)
                Text("到 /chat/completions 之前的部分填进 Base URL，换任何 OpenAI 兼容服务商都行。thinking 开关只有火山 seed 系列需要打开（它默认会深度思考，很慢），别家服务商多半会因为这个字段报 400。")
                    .font(.caption).foregroundStyle(.secondary)
                testRow(result: llmTestResult) { await testLLM() }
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
                    .foregroundStyle(.red).font(.caption).lineLimit(3)
            case nil:
                EmptyView()
            }
        }
    }

    private func testASR() async {
        asrTestResult = .testing
        let client = VolcASRClient(config: VolcASRConfig(
            apiKey: settings.asrAPIKey,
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

    private func testLLM() async {
        llmTestResult = .testing
        let client = ArkClient(config: ArkConfig(
            apiKey: settings.llmAPIKey,
            model: settings.llmModel,
            baseURL: settings.llmBaseURL,
            disableThinking: settings.llmDisableThinking))
        do {
            let reply = try await client.correct("测试链接。", glossary: "「链接」应为「连接」")
            llmTestResult = .ok("连接成功：\(reply.prefix(20))")
        } catch {
            llmTestResult = .failed(error.localizedDescription)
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
