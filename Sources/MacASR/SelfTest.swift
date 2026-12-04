import AppKit
import SwiftUI
import Carbon.HIToolbox
import MacASRCore

/// GUI 自动化自检：真的开窗、真的往事件链路投递按键，验证纯单测覆盖不到的东西
/// （⌘V 能不能粘、快捷键录制能不能收到按键、设置窗口能不能拿到键盘焦点和输入框）。
///
/// 跑法：`make uitest`。因为要拿激活权限，必须用 `open -W` 以正常 App 的方式启动，
/// 输出同时写进 --log 指定的文件。全通过退出码 0，有失败退出码 1。
/// 配置走独立的 UserDefaults suite + 临时目录，不碰用户真实设置。
@MainActor
enum SelfTest {
    struct Result {
        let name: String
        let passed: Bool
        let detail: String
    }

    /// 全部用例数（跑过的 + 跳过的），加用例时同步改这里
    private static let expectedCaseCount = 30

    private static var results: [Result] = []
    private static var skipped: [String] = []
    private static var logHandle: FileHandle?

    private static func say(_ line: String) {
        print(line)
        if let data = (line + "\n").data(using: .utf8) {
            logHandle?.write(data)
        }
    }

    private static func check(_ name: String, _ passed: Bool, _ detail: String = "") {
        results.append(Result(name: name, passed: passed, detail: detail))
        say("\(passed ? "✅" : "❌") \(name)\(detail.isEmpty ? "" : "  — \(detail)")")
    }

    /// 环境限制（比如当前会话不给激活权限）导致跑不了的用例，记下来但不算失败
    private static func skip(_ name: String, _ reason: String) {
        skipped.append(name)
        say("⏭️ \(name)  — 跳过：\(reason)")
    }

    // MARK: - 入口

    static func run(state: AppState) async -> Int32 {
        openLog()
        say("=== MacASR 自检 \(Date()) ===")
        let clipboardBackup = NSPasteboard.general.string(forType: .string)

        await probeKeyboardCapability()
        testMainMenuStructure()
        await testPasteIntoPlainTextField()
        await testPasteIntoSwiftUITextField()
        await testSettingsWindow(state: state)
        await testHotkeyRecorder()
        testHotkeyRegistration()
        testSecretFieldPasteButton()
        testSettingsPersistence(state: state)
        testLLMRequestConfig()

        if let clipboardBackup { // 还回用户的剪贴板
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(clipboardBackup, forType: .string)
        }

        // 用例总数写死一个期望值：断言被 early return 顺手吞掉时，分母缩水要能看出来
        check("用例总数符合预期（防止断言被静默跳过）", results.count + skipped.count == expectedCaseCount,
              "实跑 \(results.count) + 跳过 \(skipped.count)，期望 \(expectedCaseCount)")

        let failed = results.filter { !$0.passed }
        say("\n=== \(results.count - failed.count)/\(results.count) 通过"
            + (skipped.isEmpty ? "" : "，\(skipped.count) 跳过") + " ===")
        if !failed.isEmpty {
            say("失败项：" + failed.map(\.name).joined(separator: "、"))
        }
        say(failed.isEmpty ? "EXIT 0" : "EXIT 1")
        try? logHandle?.close()
        return failed.isEmpty ? 0 : 1
    }

    // MARK: - 1. 主菜单结构

    private static func testMainMenuStructure() {
        guard let mainMenu = NSApp.mainMenu else {
            check("主菜单存在", false, "NSApp.mainMenu 是 nil，所有 ⌘ 快捷键都不会生效")
            return
        }
        check("主菜单存在", true, "\(mainMenu.numberOfItems) 个顶级菜单")

        guard let editMenu = mainMenu.items.compactMap(\.submenu)
            .first(where: { $0.title == AppMenu.editMenuTitle }) else {
            check("编辑菜单存在", false, "没有「\(AppMenu.editMenuTitle)」菜单，文本框就没法 ⌘V")
            return
        }
        let paste = editMenu.items.first { $0.action == Selector(("paste:")) }
        check("编辑菜单里有粘贴项",
              paste?.keyEquivalent == "v" && paste?.keyEquivalentModifierMask == .command,
              "keyEquivalent=\(paste?.keyEquivalent ?? "无")")
        check("编辑菜单里有拷贝/全选",
              editMenu.items.contains { $0.action == Selector(("copy:")) }
                && editMenu.items.contains { $0.action == Selector(("selectAll:")) })
    }

    // MARK: - 2. AppKit 文本框的 ⌘V / ⌘A / ⌘X

    private static func testPasteIntoPlainTextField() async {
        guard requireKeyboard("⌘V 能粘进 AppKit 文本框"),
              requireKeyboard("⌘A/⌘X 能全选剪切") else { return }
        let secret = "sk-selftest-\(UUID().uuidString.prefix(8))"
        let window = makeWindow(title: "自检 · 粘贴")
        let field = NSTextField(frame: NSRect(x: 12, y: 12, width: 300, height: 24))
        window.contentView?.addSubview(field)
        await show(window: window, focus: field)

        setClipboard(secret)
        await press(kVK_ANSI_V, "v", [.command], in: window)
        check("⌘V 能粘进 AppKit 文本框", text(of: field, in: window) == secret,
              "读到「\(text(of: field, in: window))」")

        // 全选 + 剪切：换一段新内容，避免拿上一步的剪贴板蒙混过关
        let marker = "cut-\(UUID().uuidString.prefix(6))"
        field.stringValue = marker
        window.makeFirstResponder(field)
        setClipboard("")
        await press(kVK_ANSI_A, "a", [.command], in: window)
        await press(kVK_ANSI_X, "x", [.command], in: window)
        check("⌘A/⌘X 能全选剪切",
              text(of: field, in: window).isEmpty
                && NSPasteboard.general.string(forType: .string) == marker,
              "框里剩「\(text(of: field, in: window))」剪贴板「\(NSPasteboard.general.string(forType: .string) ?? "")」")

        window.orderOut(nil)
    }

    // MARK: - 3. SwiftUI 文本框的 ⌘V（macOS 26 起 SwiftUI 不再用 NSTextField 实现）

    /// 承接 SwiftUI binding 的小盒子
    private final class TextBox: ObservableObject {
        @Published var value = ""
    }

    private struct ProbeForm: View {
        @ObservedObject var box: TextBox
        var body: some View {
            Form {
                SecretField(placeholder: "API Key", text: $box.value, identifier: "probe")
            }
            .formStyle(.grouped)
        }
    }

    private static func testPasteIntoSwiftUITextField() async {
        let secret = "swiftui-\(UUID().uuidString.prefix(8))"
        let box = TextBox()
        let window = makeWindow(title: "自检 · SwiftUI 粘贴", height: 120)
        let hosting = NSHostingView(rootView: ProbeForm(box: box))
        hosting.frame = window.contentView?.bounds ?? .zero
        hosting.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(hosting)
        await show(window: window, focus: hosting)

        // SwiftUI 的输入框不是 NSTextField，用 Tab 走键盘导航把焦点送进去
        await press(kVK_Tab, "\t", [], in: window)
        await settle(seconds: 0.2)
        let responder = String(describing: type(of: window.firstResponder ?? window))
        check("Tab 能把焦点送进 SwiftUI 输入框",
              window.firstResponder is NSTextView, "第一响应者 = \(responder)")

        // 焦点在不在，敲一个字符最作数
        await press(kVK_ANSI_Z, "z", [], in: window)
        await settle(seconds: 0.2)
        check("SwiftUI 输入框收得到键盘输入", box.value.contains("z"), "binding = 「\(box.value)」")
        box.value = ""
        await settle(seconds: 0.1)

        if requireKeyboard("⌘V 能粘进 SwiftUI 输入框并回写 binding") {
            setClipboard(secret)
            await press(kVK_ANSI_V, "v", [.command], in: window)
            await settle(seconds: 0.3)
            check("⌘V 能粘进 SwiftUI 输入框并回写 binding", box.value == secret,
                  "binding = 「\(box.value)」")
        }

        window.orderOut(nil)
    }

    // MARK: - 4. 真实设置窗口

    private static func testSettingsWindow(state: AppState) async {
        let controller = SettingsWindowController(state: state, initialTab: .credentials)
        controller.show()
        await settle(seconds: 0.6) // 等 SwiftUI 铺视图树
        let window = controller.window

        check("设置窗口能打开并显示", window.isVisible,
              "visible=\(window.isVisible) key=\(window.isKeyWindow) appActive=\(NSApp.isActive)")

        // SwiftUI 的输入框拿到焦点才会生成平台文本视图，而且多个普通输入框共用一个
        // field editor，靠对象身份数不出来。改成挨个 Tab 过去敲一个字符，看有几项配置真的变了。
        let before = credentialValues(state)
        window.makeFirstResponder(window.contentView)
        var stops = 0
        var secureStops = 0
        var lastWasSecure = false
        for _ in 0..<12 {
            await press(kVK_Tab, "\t", [], in: window)
            guard let editor = window.firstResponder as? NSTextView else { continue }
            stops += 1
            let isSecure = String(describing: type(of: editor)).contains("Secure")
            // 连续两站都是安全框才算两个不同字段（同一个框不会连着停两次）
            if isSecure, !lastWasSecure { secureStops += 1 }
            lastWasSecure = isSecure
            await press(kVK_ANSI_A, "a", [], in: window)
        }
        await settle(seconds: 0.3)
        window.makeFirstResponder(nil)
        await settle(seconds: 0.2)

        let after = credentialValues(state)
        let changed = zip(before, after).filter { $0 != $1 }.count
        check("凭证页 5 个输入框都能打字并写回设置", changed >= 5,
              "\(stops) 次进到输入框，\(changed)/5 项配置被改到")
        check("密钥框走的是安全输入框（至少两处）", secureStops >= 2,
              "遇到 \(secureStops) 个安全输入框")

        if window.isKeyWindow {
            let secret = "settings-\(UUID().uuidString.prefix(8))"
            window.makeFirstResponder(window.contentView)
            await press(kVK_Tab, "\t", [], in: window)
            setClipboard(secret)
            await press(kVK_ANSI_V, "v", [.command], in: window)
            await settle(seconds: 0.3)
            window.makeFirstResponder(nil)
            await settle(seconds: 0.2)
            check("设置窗口里 ⌘V 能粘进去并回写设置",
                  credentialValues(state).contains { $0.contains(secret) },
                  credentialValues(state).map { String($0.prefix(12)) }.joined(separator: " | "))
        } else {
            skip("设置窗口里 ⌘V 能粘进去并回写设置",
                 canDriveKeyboard
                    ? "面板用例已覆盖粘贴链路，仅设置窗口这一处成不了 key window"
                    : "⚠️ 全部键盘用例都被跳过了，粘贴链路本次零覆盖")
        }

        window.orderOut(nil)
    }

    // MARK: - 5. 快捷键录制

    // 注意：这组不需要 key window——非 ⌘ 键直接走第一响应者，⌘ 组合走视图树的
    // performKeyEquivalent，两条路都不经过主菜单，所以锁屏环境下照样能测。
    private static func testHotkeyRecorder() async {
        let window = makeWindow(title: "自检 · 快捷键")
        let button = HotkeyCaptureButton(frame: NSRect(x: 12, y: 12, width: 200, height: 28))
        var captured: (UInt32, UInt32)?
        var recordingStates: [Bool] = []
        button.onCapture = { captured = ($0, $1) }
        button.onRecordingChanged = { recordingStates.append($0) }
        window.contentView?.addSubview(button)
        await show(window: window, focus: button)

        // 5a. 点按钮进入录制
        button.performClick(nil)
        await settle()
        check("点一下进入录制状态", button.isRecording && recordingStates.first == true,
              "isRecording=\(button.isRecording)")
        // 拿不到第一响应者的话，修饰键预览和「失焦即收尾」都会悄悄失效，
        // 而 isRecording/captured 这两个指标靠视图树的 performKeyEquivalent 兜底照样能满足
        check("录制中按钮是第一响应者", window.firstResponder === button,
              "第一响应者 = \(String(describing: type(of: window.firstResponder ?? window)))")

        // 5b. 无修饰键的普通键要被拒绝，且保持录制
        await press(kVK_ANSI_B, "b", [], in: window)
        check("裸按普通键不被采纳", captured == nil && button.isRecording,
              captured.map { "却录到了 \($0)" } ?? "")

        // 5c. ⌥⇧K：走 keyDown 路径
        await press(kVK_ANSI_K, "˚", [.option, .shift], in: window)
        check("⌥⇧K 能录上",
              captured?.0 == UInt32(kVK_ANSI_K) && captured?.1 == UInt32(optionKey | shiftKey),
              captured.map { "keyCode=\($0.0) mods=\($0.1)" } ?? "什么都没录到")
        check("录完自动退出录制", !button.isRecording && recordingStates.last == false)

        // 5d. ⌃⌘D：⌘ 组合走 performKeyEquivalent 路径
        captured = nil
        button.beginRecording()
        await settle()
        await press(kVK_ANSI_D, "d", [.command, .control], in: window)
        check("⌃⌘D 能录上（⌘ 组合走 key equivalent）",
              captured?.0 == UInt32(kVK_ANSI_D) && captured?.1 == UInt32(cmdKey | controlKey),
              captured.map { "keyCode=\($0.0) mods=\($0.1)" } ?? "什么都没录到")

        // 5e. Esc 放弃
        captured = nil
        button.beginRecording()
        await settle()
        await press(kVK_Escape, "\u{1B}", [], in: window)
        check("⎋ 放弃录制", captured == nil && !button.isRecording)

        // 5f. F13 裸键可用
        captured = nil
        button.beginRecording()
        await settle()
        await press(kVK_F13, "\u{F718}", [], in: window)
        check("F13 裸键可以直接当快捷键", captured?.0 == UInt32(kVK_F13) && captured?.1 == 0,
              captured.map { "keyCode=\($0.0) mods=\($0.1)" } ?? "什么都没录到")

        // 5g. 录制中途关窗：必须自动收尾，否则全局热键一直是注销状态，只能重启 App
        recordingStates.removeAll()
        button.beginRecording()
        await settle()
        window.performClose(nil)
        await settle(seconds: 0.3)
        check("录制中关窗会自动收尾（不然全局热键就废了）",
              !button.isRecording && recordingStates.last == false,
              "isRecording=\(button.isRecording) 状态序列=\(recordingStates)")

        // 5h. 视图被摘掉（切 Tab / SwiftUI 重建视图树）同样要收尾
        let host = makeWindow(title: "自检 · 快捷键收尾")
        host.contentView?.addSubview(button)
        await show(window: host, focus: button)
        recordingStates.removeAll()
        button.beginRecording()
        await settle()
        button.removeFromSuperview()
        await settle(seconds: 0.2)
        check("录制中视图被摘掉也会收尾",
              !button.isRecording && recordingStates.last == false,
              "isRecording=\(button.isRecording) 状态序列=\(recordingStates)")

        host.orderOut(nil)
        window.orderOut(nil)
    }

    // MARK: - 6. Carbon 全局热键注册

    private static func testHotkeyRegistration() {
        let manager = HotkeyManager()
        check("全局热键注册（F13）", manager.register(keyCode: UInt32(kVK_F13), modifiers: 0))
        manager.unregister()
        // 同一组合能重复注册，说明 unregister 真的释放掉了
        check("注销后能重新注册", manager.register(keyCode: UInt32(kVK_F13), modifiers: 0))
        manager.unregister()
    }

    // MARK: - 7. 密钥框的粘贴按钮（不依赖键盘的兜底通道）

    private static func testSecretFieldPasteButton() {
        let secret = "paste-button-\(UUID().uuidString.prefix(8))"
        setClipboard("  \(secret)\n") // 顺带验证会去掉首尾空白
        var value = ""
        let binding = Binding(get: { value }, set: { value = $0 })
        SecretField(placeholder: "", text: binding, identifier: "t").pasteFromClipboard()
        check("密钥框「粘贴」按钮能把剪贴板写进去", value == secret, "写入「\(value)」")
    }

    // MARK: - 8. 设置持久化

    private static func testSettingsPersistence(state: AppState) {
        let settings = state.settings
        settings.llmBaseURL = "https://api.example.com/v1"
        settings.llmModel = "gpt-selftest"
        settings.llmDisableThinking = false
        settings.hotkeyKeyCode = UInt32(kVK_F14)
        settings.hotkeyModifiers = UInt32(controlKey)

        let reloaded = AppSettings(defaults: selfTestDefaults, useKeychain: false)
        check("Base URL / 模型名能存下来",
              reloaded.llmBaseURL == "https://api.example.com/v1"
                && reloaded.llmModel == "gpt-selftest"
                && reloaded.llmDisableThinking == false,
              "读回 \(reloaded.llmBaseURL) / \(reloaded.llmModel) / thinking=\(reloaded.llmDisableThinking)")
        check("快捷键能存下来",
              reloaded.hotkeyKeyCode == UInt32(kVK_F14) && reloaded.hotkeyModifiers == UInt32(controlKey),
              HotkeyDisplay.description(keyCode: reloaded.hotkeyKeyCode, modifiers: reloaded.hotkeyModifiers))
        check("热键显示名正确",
              HotkeyDisplay.description(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)) == "⌥Space")
    }

    // MARK: - 9. 大模型请求按配置拼

    private static func testLLMRequestConfig() {
        let client = ArkClient(config: ArkConfig(
            apiKey: "k", model: "my-model",
            baseURL: "https://api.example.com/v1/", disableThinking: false))
        guard let request = try? client.makeRequest(text: "你好", glossary: ""),
              let body = try? JSONSerialization.jsonObject(
                with: request.httpBody ?? Data()) as? [String: Any] else {
            check("大模型请求按 Base URL 拼", false, "构造请求失败")
            return
        }
        check("大模型请求按 Base URL 拼",
              request.url?.absoluteString == "https://api.example.com/v1/chat/completions",
              request.url?.absoluteString ?? "无")
        check("模型名进了请求体", body["model"] as? String == "my-model")
        check("关掉 thinking 开关时不发该字段", body["thinking"] == nil)
    }

    // MARK: - 工具

    /// 自检专用配置，跟用户真实设置隔离
    static let selfTestDefaults: UserDefaults = {
        let suite = "com.macasr.selftest"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        return UserDefaults(suiteName: suite)!
    }()

    static func makeState() -> AppState {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macasr-selftest-\(UUID().uuidString)", isDirectory: true)
        let settings = AppSettings(defaults: selfTestDefaults, useKeychain: false)
        return AppState(settings: settings, correctionsDirectory: dir)
    }

    private static func openLog() {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--log"), index + 1 < args.count else { return }
        let path = args[index + 1]
        FileManager.default.createFile(atPath: path, contents: nil)
        logHandle = FileHandle(forWritingAtPath: path)
    }

    /// 键盘事件只送到 key window。锁屏、或者当前会话不给激活权限时，
    /// 谁也拿不到 key window——这是环境问题，不是产品 bug，对应用例跳过而不是判失败。
    private static var canDriveKeyboard = false

    private static var screenLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let locked = session["CGSSessionScreenIsLocked"] as? Bool { return locked }
        return (session["CGSSessionScreenIsLocked"] as? Int) == 1
    }

    private static func probeKeyboardCapability() async {
        for _ in 0..<6 where !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
            await settle(seconds: 0.15)
        }
        let probe = makeWindow(title: "自检 · 环境")
        let field = NSTextField(frame: NSRect(x: 12, y: 12, width: 300, height: 24))
        probe.contentView?.addSubview(field)
        await show(window: probe, focus: field)
        canDriveKeyboard = probe.isKeyWindow
        probe.orderOut(nil)

        if canDriveKeyboard {
            say("· 环境正常：拿得到 key window，键盘用例全跑")
        } else {
            say("· ⚠️ 拿不到 key window（\(screenLocked ? "屏幕已锁定" : "当前会话没给激活权限")），"
                + "键盘用例跳过；解锁屏幕后重跑 make uitest")
        }
    }

    /// 键盘用例的统一前置：环境不允许就跳过
    private static func requireKeyboard(_ name: String) -> Bool {
        guard canDriveKeyboard else {
            skip(name, screenLocked ? "屏幕锁定，拿不到 key window" : "当前会话没有激活权限")
            return false
        }
        return true
    }

    /// 用非激活面板：这样即使当前会话不给 App 激活权限（比如从终端/CI 拉起来），
    /// 窗口照样能成为 key window，键盘事件链路（主菜单 key equivalent → 响应者链）才跑得起来。
    private static func makeWindow(title: String, height: CGFloat = 60) -> NSWindow {
        let panel = NSPanel(
            contentRect: NSRect(x: 200, y: 200, width: 360, height: height),
            styleMask: [.titled, .closable, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.title = title
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        return panel
    }

    private static func show(window: NSWindow, focus responder: NSResponder) async {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.makeFirstResponder(responder)
        await settle(seconds: 0.2)
    }

    /// 把按键塞进真实事件链路：NSApp.sendEvent 会走 key equivalent → key window → 第一响应者
    private static func press(
        _ keyCode: Int, _ characters: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow
    ) async {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters.lowercased(),
                isARepeat: false,
                keyCode: UInt16(keyCode)) else { continue }
            NSApp.sendEvent(event)
        }
        await settle()
    }

    /// 让出主线程，等 NSApp 的事件循环和 SwiftUI 的更新落地
    private static func settle(seconds: Double = 0.12) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// 凭证页那 5 个输入框对应的配置项
    private static func credentialValues(_ state: AppState) -> [String] {
        [state.settings.asrAPIKey, state.settings.asrResourceID,
         state.settings.llmAPIKey, state.settings.llmBaseURL, state.settings.llmModel]
    }

    private static func setClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// 编辑中的 NSTextField，内容在 field editor 里，stringValue 不一定同步
    private static func text(of field: NSTextField, in window: NSWindow) -> String {
        if let editor = window.fieldEditor(false, for: field) as? NSTextView,
           window.firstResponder === editor {
            return editor.string
        }
        return field.stringValue
    }

}
