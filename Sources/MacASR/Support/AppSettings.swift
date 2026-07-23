import Foundation
import Carbon.HIToolbox
import ServiceManagement

/// 全部用户配置。普通项存 UserDefaults，密钥存 Keychain。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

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

    // MARK: - 火山 ASR 凭证

    @Published var asrAPIKey: String {
        didSet { Keychain.set(asrAPIKey, account: "asr_api_key") }
    }
    @Published var asrAppID: String {
        didSet { defaults.set(asrAppID, forKey: "asrAppID") }
    }
    @Published var asrAccessToken: String {
        didSet { Keychain.set(asrAccessToken, account: "asr_access_token") }
    }
    @Published var asrResourceID: String {
        didSet { defaults.set(asrResourceID, forKey: "asrResourceID") }
    }

    // MARK: - 方舟 LLM

    @Published var arkAPIKey: String {
        didSet { Keychain.set(arkAPIKey, account: "ark_api_key") }
    }
    @Published var arkModel: String {
        didSet { defaults.set(arkModel, forKey: "arkModel") }
    }

    var hasASRCredentials: Bool {
        !asrAPIKey.isEmpty || (!asrAppID.isEmpty && !asrAccessToken.isEmpty)
    }
    var hasArkCredentials: Bool {
        !arkAPIKey.isEmpty && !arkModel.isEmpty
    }

    private init() {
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
        asrAPIKey = Self.loadSecret(defaults, keychain: "asr_api_key", bootstrap: "bootstrapASRKey")
        asrAppID = defaults.string(forKey: "asrAppID") ?? ""
        asrAccessToken = Keychain.get("asr_access_token") ?? ""
        // 豆包流式语音识别 2.0（seed-asr）小时版；1.0 用 volc.bigasr.sauc.duration
        asrResourceID = defaults.string(forKey: "asrResourceID") ?? "volc.seedasr.sauc.duration"
        arkAPIKey = Self.loadSecret(defaults, keychain: "ark_api_key", bootstrap: "bootstrapArkKey")
        arkModel = defaults.string(forKey: "arkModel") ?? "doubao-seed-1-6-flash-250828"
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
