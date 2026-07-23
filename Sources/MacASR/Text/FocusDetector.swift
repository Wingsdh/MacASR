import Foundation
import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// 录音开始时对焦点状态拍一张快照：在输入框里就直接上屏，否则走剪贴板
struct FocusSnapshot {
    enum Mode {
        case textInput   // 焦点在可编辑文本控件
        case clipboard   // 无焦点输入框（或密码框），结果进剪贴板
    }

    var mode: Mode
    var isSecure: Bool
    var appName: String
    var element: AXUIElement?
}

enum FocusDetector {
    /// 判定为文本输入框的 AXRole 集合
    private static let textRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField",
    ]
    /// 拿到这些角色（或拿不到元素）说明 AX 树可能没建好，值得开开关重试
    private static let inconclusiveRoles: Set<String> = [
        "AXWindow", "AXWebArea", "AXGroup", "AXUnknown", "AXScrollArea",
    ]

    static func capture() async -> FocusSnapshot {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName = frontApp?.localizedName ?? "未知应用"

        // 系统级 secure input（密码框/loginwindow）直接拒绝注入
        if IsSecureEventInputEnabled() {
            return FocusSnapshot(mode: .clipboard, isSecure: true, appName: appName, element: nil)
        }

        var result = classify(frontApp: frontApp, appName: appName)
        guard case .inconclusive = result else { return result.snapshot! }

        guard let frontApp else {
            return FocusSnapshot(mode: .clipboard, isSecure: false, appName: appName, element: nil)
        }
        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)

        // Chromium/Electron 默认不建 AX 树。先试 Electron 的开关（无副作用）
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        try? await Task.sleep(for: .milliseconds(80))
        result = classify(frontApp: frontApp, appName: appName)
        if case .inconclusive = result {
            // Chrome 本体只认 AXEnhancedUserInterface（有窗口管理副作用，用完关掉）
            AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            try? await Task.sleep(for: .milliseconds(120))
            result = classify(frontApp: frontApp, appName: appName)
            AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }

        switch result {
        case .conclusive(let snapshot):
            return snapshot
        case .inconclusive(let element):
            return FocusSnapshot(mode: .clipboard, isSecure: false, appName: appName, element: element)
        }
    }

    /// 结束后校验用：读焦点元素当前文本（部分 app 读不到，返回 nil）
    static func readValue(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let string = value as? String else { return nil }
        return string
    }

    /// 当前焦点元素还是不是录音时那个（用户切走了就别硬替换）
    static func focusStillOn(_ element: AXUIElement) -> Bool {
        guard let current = focusedElement(pid: nil) else { return false }
        return CFEqual(current, element)
    }

    // MARK: - 内部

    private enum Classification {
        case conclusive(FocusSnapshot)
        case inconclusive(AXUIElement?)

        var snapshot: FocusSnapshot? {
            if case .conclusive(let snapshot) = self { return snapshot }
            return nil
        }
    }

    private static func classify(frontApp: NSRunningApplication?, appName: String) -> Classification {
        guard let element = focusedElement(pid: frontApp?.processIdentifier) else {
            return .inconclusive(nil)
        }

        let role = stringAttribute(element, kAXRoleAttribute)
        let subrole = stringAttribute(element, kAXSubroleAttribute)

        // 密码框：坚决不注入
        if subrole == "AXSecureTextField" {
            return .conclusive(FocusSnapshot(mode: .clipboard, isSecure: true, appName: appName, element: element))
        }

        if let role, textRoles.contains(role) {
            return .conclusive(FocusSnapshot(mode: .textInput, isSecure: false, appName: appName, element: element))
        }

        // 能力判据：AXValue 可写 + 有光标位置的，基本是可编辑区（覆盖 Role 不标准的自绘编辑器）
        if isSettable(element, kAXValueAttribute), hasAttribute(element, "AXSelectedTextRange") {
            return .conclusive(FocusSnapshot(mode: .textInput, isSecure: false, appName: appName, element: element))
        }

        // 明确拿到一个非文本控件（按钮/列表等）→ 确定走剪贴板
        if let role, !inconclusiveRoles.contains(role) {
            return .conclusive(FocusSnapshot(mode: .clipboard, isSecure: false, appName: appName, element: element))
        }
        return .inconclusive(element)
    }

    /// 先用前台 app 域查焦点（个别 app 对 system-wide 查询报 CannotComplete），失败退回 system-wide
    private static func focusedElement(pid: pid_t?) -> AXUIElement? {
        if let pid {
            let appElement = AXUIElementCreateApplication(pid)
            if let element = copyElement(appElement, kAXFocusedUIElementAttribute) {
                return element
            }
        }
        return copyElement(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)
    }

    private static func copyElement(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(parent, attribute as CFString, &value)
        guard error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        return settable.boolValue
    }

    private static func hasAttribute(_ element: AXUIElement, _ attribute: String) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
    }
}
