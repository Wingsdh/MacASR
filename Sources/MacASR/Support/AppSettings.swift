import Foundation
import Carbon.HIToolbox
import ServiceManagement

/// 全部用户配置。普通项存 UserDefaults，密钥存 Keychain。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    static let defaultLLMBaseURL = "https://ark.cn-beijing.volces.com/api/v3"
    static let defaultLLMModel = "doubao-seed-1-6-flash-250828"

    private let defaults: UserDefaults
    /// 自检模式下为 false：密钥只留在内存里，绝不碰用户真实的 Keychain 条目
    private let useKeychain: Bool

    // MARK: - 快捷键（默认 ⌥Space）

    @Published var hotkeyKeyCode: UInt32 {
        didSet { defaults.set(Int(hotkeyKeyCode), forKey: "hotkeyKeyCode") }
    }
    @Published var hotkeyModifiers: UInt32 {
        didSet { defaults.set(Int(hotkeyModifiers), forKey: "hotkeyModifiers") }
    }

    // MARK: - 行为开关

    @Published var llmEnabled: Bool {
        didSet { defaults.set(llmEnabled, forKey: "llmEnabled") }
    }
    @Published var autoReplace: Bool {
        didSet { defaults.set(autoReplace, forKey: "autoReplace") }
    }
    @Published var soundEnabled: Bool {
        didSet { defaults.set(soundEnabled, forKey: "soundEnabled") }
    }
    @Published var maxRecordSeconds: Int {
        didSet { defaults.set(maxRecordSeconds, forKey: "maxRecordSeconds") }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: "launchAtLogin")
            applyLaunchAtLogin()
        }
    }

    // MARK: - 火山 ASR 凭证（只支持新版控制台 API Key 单头鉴权）

    @Published var asrAPIKey: String {
        didSet { saveSecret(asrAPIKey, account: "asr_api_key") }
    }
    @Published var asrResourceID: String {
        didSet { defaults.set(asrResourceID, forKey: "asrResourceID") }
    }

    // MARK: - 大模型纠错（OpenAI 兼容接口，可指向任意服务商）

    @Published var llmAPIKey: String {
        didSet { saveSecret(llmAPIKey, account: "ark_api_key") }
    }
    @Published var llmBaseURL: String {
        didSet { defaults.set(llmBaseURL, forKey: "llmBaseURL") }
    }
    @Published var llmModel: String {
        didSet { defaults.set(llmModel, forKey: "arkModel") }
    }
    /// 火山 seed 系列默认会深度思考，发 thinking:disabled 才有低延迟；
    /// 其他服务商（OpenAI/DeepSeek…）不认这个字段，指过去时要关掉。
    @Published var llmDisableThinking: Bool {
        didSet { defaults.set(llmDisableThinking, forKey: "llmDisableThinking") }
    }

    var hasASRCredentials: Bool { !asrAPIKey.isEmpty }
    var hasLLMCredentials: Bool {
        !llmAPIKey.isEmpty && !llmModel.isEmpty && !llmBaseURL.isEmpty
    }

    /// 测试可以塞一个独立的 UserDefaults suite 进来，别污染真实配置
    init(defaults: UserDefaults = .standard, useKeychain: Bool = true) {
        self.defaults = defaults
        self.useKeychain = useKeychain
        hotkeyKeyCode = defaults.object(forKey: "hotkeyKeyCode") != nil
            ? UInt32(defaults.integer(forKey: "hotkeyKeyCode")) : UInt32(kVK_Space)
        hotkeyModifiers = defaults.object(forKey: "hotkeyModifiers") != nil
            ? UInt32(defaults.integer(forKey: "hotkeyModifiers")) : UInt32(optionKey)
        llmEnabled = defaults.object(forKey: "llmEnabled") as? Bool ?? true
        autoReplace = defaults.object(forKey: "autoReplace") as? Bool ?? true
        soundEnabled = defaults.object(forKey: "soundEnabled") as? Bool ?? true
        maxRecordSeconds = defaults.object(forKey: "maxRecordSeconds") as? Int ?? 300
        launchAtLogin = defaults.bool(forKey: "launchAtLogin")
        // bootstrap：允许用 defaults write com.macasr.app bootstrapASRKey/bootstrapArkKey 预置密钥，
        // 首次启动时迁入 Keychain 并删掉明文（App 自己写的 Keychain 条目读取时不会弹授权框）
        asrAPIKey = useKeychain
            ? Self.loadSecret(defaults, keychain: "asr_api_key", bootstrap: "bootstrapASRKey") : ""
        // 豆包流式语音识别 2.0（seed-asr）小时版；1.0 用 volc.bigasr.sauc.duration
        asrResourceID = defaults.string(forKey: "asrResourceID") ?? "volc.seedasr.sauc.duration"
        llmAPIKey = useKeychain
            ? Self.loadSecret(defaults, keychain: "ark_api_key", bootstrap: "bootstrapArkKey") : ""
        llmBaseURL = defaults.string(forKey: "llmBaseURL") ?? Self.defaultLLMBaseURL
        llmModel = defaults.string(forKey: "arkModel") ?? Self.defaultLLMModel
        llmDisableThinking = defaults.object(forKey: "llmDisableThinking") as? Bool ?? true
    }

    private func saveSecret(_ value: String, account: String) {
        guard useKeychain else { return }
        Keychain.set(value, account: account)
    }

    private static func loadSecret(_ defaults: UserDefaults, keychain account: String, bootstrap: String) -> String {
        if let existing = Keychain.get(account), !existing.isEmpty {
            return existing
        }
        if let pending = defaults.string(forKey: bootstrap), !pending.isEmpty {
            Keychain.set(pending, account: account)
            defaults.removeObject(forKey: bootstrap)
            return pending
        }
        return ""
    }

    private func applyLaunchAtLogin() {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // 未装进 /Applications 或 ad-hoc 签名时可能失败，不阻塞其他功能
            NSLog("设置开机自启失败: \(error.localizedDescription)")
        }
    }
}
