import Foundation
import CoreGraphics

/// 用 CGEvent 把文字"打"进当前焦点应用。
/// 注入在专用串行队列执行，保证多段文字顺序不乱，也不阻塞主线程。
final class TextInjector {
    private let queue = DispatchQueue(label: "com.macasr.inject")

    /// 一次键盘事件最多带的 UTF-16 单元数（系统上限 20）
    private static let chunkSize = 18

    /// 追加打字（异步排队）
    func typeText(_ text: String) {
        guard !text.isEmpty else { return }
        queue.async { Self.performType(text) }
    }

    /// 退格 count 个字符后重打 replacement，completion 在注入完成后回调（主线程）
    func replace(backspaceCount: Int, with replacement: String, completion: (() -> Void)? = nil) {
        queue.async {
            Self.performBackspace(count: backspaceCount)
            Self.performType(replacement)
            if let completion {
                DispatchQueue.main.async(execute: completion)
            }
        }
    }

    /// 所有已排队的注入做完后回调（主线程）
    func notifyIdle(_ completion: @escaping () -> Void) {
        queue.async {
            DispatchQueue.main.async(execute: completion)
        }
    }

    // MARK: - 底层实现

    private static func performType(_ text: String) {
        let utf16 = Array(text.utf16)
        var index = 0
        while index < utf16.count {
            // 避免把代理对拆到两个事件里
            var end = min(index + chunkSize, utf16.count)
            if end < utf16.count, utf16[end - 1] >= 0xD800, utf16[end - 1] <= 0xDBFF {
                end -= 1
            }
            var chunk = Array(utf16[index..<end])
            index = end

            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { continue }
            down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            // 清掉修饰键：用户可能还按着快捷键的 ⌥ 没松开
            down.flags = []
            up.flags = []
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            usleep(4000) // 给目标 app 一点消化时间，避免丢字
        }
    }

    private static func performBackspace(count: Int) {
        guard count > 0 else { return }
        for _ in 0..<count {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: false) else { continue }
            down.flags = []
            up.flags = []
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            usleep(2500)
        }
    }
}
