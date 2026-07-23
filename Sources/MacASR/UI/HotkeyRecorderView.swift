import SwiftUI
import AppKit
import Carbon.HIToolbox

/// 点击后按下新组合键即可改绑快捷键
struct HotkeyRecorderView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var state: AppState

    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stopRecording() : startRecording()
        } label: {
            Text(recording ? "请按下新快捷键…" : state.hotkeyDescription)
                .frame(minWidth: 130)
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        recording = true
        state.suspendHotkey() // 别让全局热键把按键吃掉
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            defer { stopRecording() }
            if event.keyCode == 53 { return nil } // Esc = 放弃

            let carbonModifiers = HotkeyDisplay.carbonModifiers(from: event.modifierFlags)
            let keyCode = UInt32(event.keyCode)
            let isFunctionKey = (UInt32(kVK_F1)...UInt32(kVK_F12)).contains(keyCode)
            // 普通键必须带修饰键，功能键可以裸用
            guard carbonModifiers != 0 || isFunctionKey else { return nil }

            settings.hotkeyKeyCode = keyCode
            settings.hotkeyModifiers = carbonModifiers
            return nil
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        recording = false
        state.applyHotkey()
    }
}
