import Foundation
import AppKit
import SwiftUI
import ApplicationServices
import MacASRCore

/// 整个 App 的状态机：
/// idle → recording →（快捷键/超时）→ finishing（等 ASR 终稿）→ correcting（LLM）→ done → idle
@MainActor
final class AppState: ObservableObject {
    enum Phase: Equatable {
        case idle
        case recording
        case finishing
        case correcting
        case replacing
        case done(String)
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var definiteText = ""
    @Published var interimText = ""
    @Published var audioLevel: Float = 0
    @Published var isTextInputMode = false
    @Published var targetAppName = ""
    /// 热键注册失败（组合被系统或别的 App 占了）
    @Published var hotkeyUnavailable = false

    let settings: AppSettings
    let corrections: CorrectionStore

    private let audio = AudioCapture()
    private let injector = TextInjector()
    private let hotkey = HotkeyManager()
    private var panel: FloatingPanelController?
    private var asr: VolcASRClient?
    private var snapshot: FocusSnapshot?
    private var escMonitor: Any?
    private var maxDurationTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    /// 会话代数：旧会话的异步回调不允许影响新会话
    private var generation = 0
    /// 正在启动录音（phase 还没来得及变成 .recording）
    private var startingUp = false

    var isRecording: Bool { phase == .recording }

    /// 自检模式会塞进独立的配置和纠错集目录，别污染用户真实设置
    init(settings: AppSettings = .shared, correctionsDirectory: URL? = nil) {
        self.settings = settings
        self.corrections = CorrectionStore(directory: correctionsDirectory)
    }

    // MARK: - 生命周期

    func setUp() {
        panel = FloatingPanelController(state: self)
        hotkey.onToggle = { [weak self] in self?.toggle() }
        applyHotkey()

        audio.onLevel = { [weak self] level in
            guard let self, self.phase == .recording else { return }
            // 平滑一下，波形不至于太跳
            self.audioLevel = self.audioLevel * 0.6 + level * 0.4
        }
    }

    func applyHotkey() {
        hotkeyUnavailable = !hotkey.register(
            keyCode: settings.hotkeyKeyCode, modifiers: settings.hotkeyModifiers)
        objectWillChange.send() // hotkeyDescription 是计算属性，手动催一次刷新
    }

    /// 录制快捷键时要暂停全局热键，避免按键被自己吃掉
    func suspendHotkey() { hotkey.unregister() }

    var hotkeyDescription: String {
        HotkeyDisplay.description(keyCode: settings.hotkeyKeyCode, modifiers: settings.hotkeyModifiers)
    }

    // MARK: - 主入口

    func toggle() {
        switch phase {
        case .idle, .done, .failed:
            // startRecording 要 await 焦点检测（Chromium 场景要等 200ms）才会把 phase 置成
            // .recording，这中间再按一次快捷键会并发起第二路录音，重复 installTap 直接崩。
            guard !startingUp else { return }
            startingUp = true
            Task { await startRecording() }
        case .recording:
            Task { await stopAndFinalize() }
        case .finishing, .correcting, .replacing:
            break // 正在收尾，不响应
        }
    }

    // MARK: - 开始录音

    private func startRecording() async {
        defer { startingUp = false } // 函数返回时录音要么已经跑起来，要么已经失败退出
        guard settings.hasASRCredentials else {
            showTransient(.failed("请先在设置里填写火山语音 API Key"), seconds: 3)
            NSApp.sendAction(#selector(AppDelegate.openSettings), to: nil, from: nil)
            return
        }

        generation += 1
        let gen = generation
        hideTask?.cancel()
        definiteText = ""
        interimText = ""
        audioLevel = 0

        // 辅助功能没授权也能用：降级为纯剪贴板模式
        let trusted = AXIsProcessTrusted()
        let snap = trusted
            ? await FocusDetector.capture()
            : FocusSnapshot(mode: .clipboard, isSecure: false, appName: "", element: nil)
        // 焦点检测是异步的，等它的这段时间里会话可能已经被取消/重开
        guard generation == gen else { return }
        snapshot = snap
        isTextInputMode = snap.mode == .textInput
        targetAppName = snap.appName

        // 纠错集的正词直传给识别引擎当热词
        let hotwords = corrections.rules
            .filter { $0.enabled && !$0.right.isEmpty }
            .map(\.right)
        let client = VolcASRClient(config: VolcASRConfig(
            apiKey: settings.asrAPIKey,
            resourceID: settings.asrResourceID,
            hotwords: hotwords))
        asr = client

        client.onDefinite = { [weak self] text in
            Task { @MainActor [weak self] in self?.handleDefinite(text, gen: gen) }
        }
        client.onPartial = { [weak self] text in
            Task { @MainActor [weak self] in self?.handlePartial(text, gen: gen) }
        }
        client.onError = { [weak self] error in
            Task { @MainActor [weak self] in self?.handleASRError(error, gen: gen) }
        }
        audio.onChunk = { [weak client] chunk in
            client?.send(audio: chunk)
        }

        phase = .recording
        panel?.show()
        playSound("Tink")

        do {
            try await client.start()
            try await audio.start()
        } catch {
            guard generation == gen else { return }
            audio.stop()
            client.cancel()
            asr = nil
            showTransient(.failed(error.localizedDescription), seconds: 4)
            return
        }
        guard generation == gen else { return }

        installEscMonitor()
        maxDurationTask = Task { [weak self] in
            let seconds = self?.settings.maxRecordSeconds ?? 300
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.generation == gen, self.phase == .recording else { return }
            await self.stopAndFinalize()
        }
    }

    // MARK: - 结束、纠错、上屏

    private func stopAndFinalize() async {
        guard phase == .recording, let client = asr else { return }
        let gen = generation

        phase = .finishing
        removeEscMonitor()
        maxDurationTask?.cancel()
        audio.stop() // 同步把尾巴音频冲给 asr

        do {
            try await client.finish()
        } catch {
            // 终稿等待失败不致命：已确定的句子还在
            NSLog("等待终稿失败: \(error.localizedDescription)")
        }
        // 让还在路上的 onDefinite 回调落地
        await Task.yield()
        guard generation == gen else { return }

        interimText = ""
        asr = nil
        let rawText = definiteText

        guard !rawText.isEmpty else {
            playSound("Pop")
            showTransient(.done("未识别到内容"), seconds: 1.5)
            return
        }

        // LLM 终稿纠错
        var corrected = rawText
        var llmNote = ""
        if settings.llmEnabled, settings.hasLLMCredentials {
            phase = .correcting
            do {
                let ark = ArkClient(config: ArkConfig(
                    apiKey: settings.llmAPIKey,
                    model: settings.llmModel,
                    baseURL: settings.llmBaseURL,
                    disableThinking: settings.llmDisableThinking))
                corrected = corrections.apply(try await ark.correct(rawText, glossary: corrections.glossaryPrompt()))
            } catch {
                llmNote = "（AI 纠错失败，保留原文）"
            }
            guard generation == gen else { return }
        }

        playSound("Pop")

        if snapshot?.mode == .textInput {
            await deliverToTextInput(rawText: rawText, corrected: corrected, note: llmNote, gen: gen)
        } else {
            copyToClipboard(corrected)
            showTransient(.done("已复制，⌘V 粘贴" + llmNote), seconds: 2.5)
        }
    }

    private func deliverToTextInput(rawText: String, corrected: String, note: String, gen: Int) async {
        // 实时上屏的文字已经在输入框里；只有纠错结果不同才需要替换
        guard corrected != rawText, settings.autoReplace else {
            definiteText = corrected
            showTransient(.done("完成" + note), seconds: 1.5)
            return
        }

        phase = .replacing
        // 等实时注入全部落地；事件投递到目标 app 是异步的，再多等一拍才能读到新值
        await withCheckedContinuation { continuation in
            injector.notifyIdle { continuation.resume() }
        }
        try? await Task.sleep(for: .milliseconds(150))
        guard generation == gen else { return }

        if let element = snapshot?.element {
            // 焦点已经不在录音时那个输入框上 → 别硬替换
            if !FocusDetector.focusStillOn(element) {
                copyToClipboard(corrected)
                showTransient(.done("焦点已切换，纠错稿已复制 ⌘V"), seconds: 3)
                return
            }
            // 能读到值就校验结尾是不是我们刚打的内容（读不到就按用户选择盲替换）
            if let currentValue = FocusDetector.readValue(element), !currentValue.hasSuffix(rawText) {
                copyToClipboard(corrected)
                showTransient(.done("输入框内容已变化，纠错稿已复制 ⌘V"), seconds: 3)
                return
            }
        }

        definiteText = corrected
        await withCheckedContinuation { continuation in
            injector.replace(backspaceCount: rawText.count, with: corrected) {
                continuation.resume()
            }
        }
        guard generation == gen else { return }
        showTransient(.done("完成（已 AI 纠错）"), seconds: 1.5)
    }

    // MARK: - 取消

    func cancelRecording() {
        guard phase == .recording else { return }
        generation += 1
        removeEscMonitor()
        maxDurationTask?.cancel()
        audio.stop()
        asr?.cancel()
        asr = nil
        phase = .idle
        panel?.hide()
    }

    // MARK: - ASR 回调

    private func handleDefinite(_ text: String, gen: Int) {
        guard generation == gen else { return }
        let fixed = corrections.apply(text)
        definiteText += fixed
        if snapshot?.mode == .textInput {
            injector.typeText(fixed)
        }
    }

    private func handlePartial(_ text: String, gen: Int) {
        guard generation == gen, phase == .recording || phase == .finishing else { return }
        interimText = corrections.apply(text)
    }

    private func handleASRError(_ error: Error, gen: Int) {
        guard generation == gen else { return }
        guard phase == .recording || phase == .finishing else { return }
        removeEscMonitor()
        maxDurationTask?.cancel()
        audio.stop()
        asr = nil
        // 已经识别出的内容别丢：塞进剪贴板
        if !definiteText.isEmpty, snapshot?.mode != .textInput {
            copyToClipboard(definiteText)
        }
        showTransient(.failed(error.localizedDescription), seconds: 4)
    }

    // MARK: - 工具

    private func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func showTransient(_ endPhase: Phase, seconds: Double) {
        phase = endPhase
        panel?.show()
        hideTask?.cancel()
        let gen = generation
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.generation == gen else { return }
            if case .recording = self.phase { return }
            self.phase = .idle
            self.panel?.hide()
        }
    }

    private func playSound(_ name: String) {
        guard settings.soundEnabled else { return }
        NSSound(named: name)?.play()
    }

    private func installEscMonitor() {
        removeEscMonitor()
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc
                Task { @MainActor [weak self] in self?.cancelRecording() }
            }
        }
    }

    private func removeEscMonitor() {
        if let escMonitor {
            NSEvent.removeMonitor(escMonitor)
            self.escMonitor = nil
        }
    }
}
