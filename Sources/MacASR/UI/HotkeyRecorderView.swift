import SwiftUI
import AppKit
import Carbon.HIToolbox

/// 快捷键录制按钮。必须是真正的第一响应者去接 keyDown / performKeyEquivalent——
/// 上一版用 NSEvent local monitor，在 SwiftUI 的按钮场景下根本收不到按键，所以怎么按都改不了。
final class HotkeyCaptureButton: NSButton {
    /// 录到新组合键：(keyCode, Carbon 修饰键)
    var onCapture: ((UInt32, UInt32) -> Void)?
    /// 录制开关变化，用来挂起/恢复全局热键
    var onRecordingChanged: ((Bool) -> Void)?

    var idleTitle: String = "" {
        didSet { if !isRecording { title = idleTitle } }
    }

    private(set) var isRecording = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(toggleRecording)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { true }

    override func resignFirstResponder() -> Bool {
        endRecording()
        return true
    }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width = max(size.width, 170) // 别让「请按下新快捷键…」把布局撑来撑去
        return size
    }

    @objc func toggleRecording() {
        isRecording ? endRecording() : beginRecording()
    }

    func beginRecording() {
        guard !isRecording else { return }
        isRecording = true
        title = "请按下新快捷键…"
        window?.makeFirstResponder(self)
        onRecordingChanged?(true)
    }

    func endRecording() {
        guard isRecording else { return }
        isRecording = false
        title = idleTitle
        onRecordingChanged?(false)
    }

    // ⌘ 组合键先走 performKeyEquivalent，其余走 keyDown，两条路都要拦
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isRecording, handle(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if isRecording, handle(event) { return }
        super.keyDown(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        if isRecording {
            let symbols = HotkeyDisplay.symbols(forCarbon: HotkeyDisplay.carbonModifiers(from: event.modifierFlags))
            title = symbols.isEmpty ? "请按下新快捷键…" : symbols + "…"
        }
        super.flagsChanged(with: event)
    }

    /// 返回 true 表示事件已消费
    @discardableResult
    func handle(_ event: NSEvent) -> Bool {
        let keyCode = UInt32(event.keyCode)
        if keyCode == UInt32(kVK_Escape) { // 放弃
            endRecording()
            return true
        }
        let modifiers = HotkeyDisplay.carbonModifiers(from: event.modifierFlags)
        // 普通键必须带修饰键，F 系列可以裸用
        guard modifiers != 0 || HotkeyDisplay.isFunctionKey(keyCode) else {
            NSSound.beep()
            title = "要带 ⌃⌥⇧⌘ 或用 F 键"
            return true // 吞掉，继续等下一次按键
        }
        endRecording()
        onCapture?(keyCode, modifiers)
        title = HotkeyDisplay.description(keyCode: keyCode, modifiers: modifiers)
        return true
    }
}

struct HotkeyRecorderView: NSViewRepresentable {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var state: AppState

    func makeNSView(context: Context) -> HotkeyCaptureButton {
        let button = HotkeyCaptureButton(frame: .zero)
        button.idleTitle = state.hotkeyDescription
        button.onRecordingChanged = { recording in
            // 录制期间必须放掉全局热键，否则按到当前快捷键会直接开始听写
            recording ? state.suspendHotkey() : state.applyHotkey()
        }
        button.onCapture = { keyCode, modifiers in
            settings.hotkeyKeyCode = keyCode
            settings.hotkeyModifiers = modifiers
            state.applyHotkey()
        }
        return button
    }

    func updateNSView(_ button: HotkeyCaptureButton, context: Context) {
        button.idleTitle = state.hotkeyDescription
    }
}
