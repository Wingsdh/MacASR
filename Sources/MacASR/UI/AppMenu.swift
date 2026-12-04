import AppKit

/// 主菜单。菜单栏 App（LSUIElement）不显示菜单栏，但 **⌘C/⌘V/⌘A 这些编辑快捷键
/// 全靠主菜单的 key equivalent 分发给第一响应者**——不建主菜单，设置窗口里就粘贴不了东西。
enum AppMenu {
    /// 自动化测试要按标题找到这几项
    static let editMenuTitle = "编辑"

    @MainActor
    static func install(target: AnyObject?, settingsAction: Selector) {
        let mainMenu = NSMenu()

        // 应用菜单：第一项的子菜单标题会被系统当成 App 名
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "MacASR")
        appMenu.addItem(withTitle: "关于 MacASR",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = appMenu.addItem(withTitle: "设置…", action: settingsAction, keyEquivalent: ",")
        settingsItem.target = target
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 MacASR",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 MacASR",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // 编辑菜单：用字符串 selector，避免和 NSObject.copy() 之类撞签名
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: editMenuTitle)
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: Selector(("cut:")), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: Selector(("copy:")), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: Selector(("paste:")), keyEquivalent: "v")
        let pasteMatch = editMenu.addItem(withTitle: "粘贴并匹配样式",
                                          action: Selector(("pasteAsPlainText:")), keyEquivalent: "V")
        pasteMatch.keyEquivalentModifierMask = [.command, .option, .shift]
        editMenu.addItem(withTitle: "删除", action: Selector(("delete:")), keyEquivalent: "")
        editMenu.addItem(withTitle: "全选", action: Selector(("selectAll:")), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // 窗口菜单：⌘W 关设置窗口
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }
}
