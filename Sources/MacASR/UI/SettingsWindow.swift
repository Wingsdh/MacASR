import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController {
    /// 自动化测试要拿到它做真实按键投递
    let window: NSWindow
    private var closeObserver: NSObjectProtocol?

    init(state: AppState, initialTab: SettingsView.Tab = .general) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false)
        window.title = "MacASR 设置"
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("MacASRSettings")
        window.contentView = NSHostingView(
            rootView: SettingsView(selection: initialTab)
                .environmentObject(state)
                .environmentObject(state.settings)
                .environmentObject(state.corrections))
        window.center()

        // 兜底：不管录制快捷键时窗口是怎么被关掉的，关完一定把全局热键装回去
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated { state.applyHotkey() }
        }
    }

    deinit {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
    }

    func show() {
        // 菜单栏 App 是 .accessory，不主动 activate 的话窗口拿不到键盘焦点，
        // 表现就是「点得动但打不进字、粘不了」
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}
