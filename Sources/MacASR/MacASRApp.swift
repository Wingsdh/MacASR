import AppKit

@main
struct MacASRApp {
    @MainActor
    static func main() {
        // --selftest：跑 GUI 自动化自检后退出，退出码代表结果
        let mode: AppDelegate.Mode = CommandLine.arguments.contains("--selftest") ? .selfTest : .normal
        let app = NSApplication.shared
        let delegate = AppDelegate(mode: mode)
        app.delegate = delegate
        // 正常运行是菜单栏应用（不占 Dock）；自检时必须是 .regular，
        // 否则 open 起来的 LSUIElement 进程拿不到激活权限，窗口成不了 key window，键盘用例没法跑
        app.setActivationPolicy(mode == .selfTest ? .regular : .accessory)
        app.run()
    }
}
