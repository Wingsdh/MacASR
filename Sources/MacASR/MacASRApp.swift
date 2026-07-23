import AppKit

@main
struct MacASRApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // 菜单栏应用，不占 Dock
        app.run()
    }
}
