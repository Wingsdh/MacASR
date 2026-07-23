import AppKit
import SwiftUI
import Combine
import AVFoundation
import ApplicationServices
import MacASRCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()

    private var statusItem: NSStatusItem?
    private var settingsWindow: SettingsWindowController?
    private var toggleMenuItem: NSMenuItem?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        appState.setUp()
        setUpStatusItem()
        requestPermissionsUpFront()

        appState.$phase
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in self?.updateStatusIcon(for: phase) }
            .store(in: &cancellables)
    }

    // MARK: - 菜单栏

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        item.button?.image = Self.icon(recording: false)
        item.button?.toolTip = "MacASR 语音输入"

        let menu = NSMenu()

        let toggle = NSMenuItem(title: "开始听写", action: #selector(toggleDictation), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        toggleMenuItem = toggle

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 MacASR", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        item.menu = menu
    }

    private func updateStatusIcon(for phase: AppState.Phase) {
        statusItem?.button?.image = Self.icon(recording: appState.isRecording)
        switch phase {
        case .recording:
            toggleMenuItem?.title = "停止听写"
        default:
            toggleMenuItem?.title = "开始听写（\(appState.hotkeyDescription)）"
        }
    }

    private static func icon(recording: Bool) -> NSImage? {
        if recording {
            let image = NSImage(
                systemSymbolName: "record.circle.fill",
                accessibilityDescription: "正在录音")
            let config = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
            let colored = image?.withSymbolConfiguration(config)
            colored?.isTemplate = false
            return colored
        }
        let image = NSImage(systemSymbolName: "waveform.circle", accessibilityDescription: "MacASR")
        image?.isTemplate = true
        return image
    }

    // MARK: - 动作

    @objc func toggleDictation() {
        appState.toggle()
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(state: appState)
        }
        settingsWindow?.show()
    }

    // MARK: - 权限

    private func requestPermissionsUpFront() {
        // 麦克风：先弹一次，避免第一次听写时卡顿
        Task { _ = await AudioCapture.requestPermission() }

        // 辅助功能：没授权就引导去系统设置（文字注入和焦点检测需要）
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }
}
