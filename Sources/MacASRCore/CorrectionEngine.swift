import Foundation

/// 一条固定纠错规则：识别结果里出现「错词」就替换成「正词」
public struct CorrectionRule: Codable, Identifiable, Equatable {
    public var id: UUID
    public var wrong: String
    public var right: String
    public var enabled: Bool

    public init(id: UUID = UUID(), wrong: String, right: String, enabled: Bool = true) {
        self.id = id
        self.wrong = wrong
        self.right = right
        self.enabled = enabled
    }
}

/// 纠错集：本地确定性替换 + 生成给 LLM 的词表提示。
/// 规则持久化为 JSON，存放在 Application Support/MacASR/corrections.json
public final class CorrectionStore: ObservableObject {
    @Published public var rules: [CorrectionRule] {
        didSet { save() }
    }

    private let fileURL: URL

    public init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacASR", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("corrections.json")
        if let data = try? Data(contentsOf: fileURL),
           let loaded = try? JSONDecoder().decode([CorrectionRule].self, from: data) {
            rules = loaded
        } else {
            rules = []
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(rules) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    /// 确定性替换：单遍扫描，同一位置长规则优先。
    /// 这样「北京大学→北京大学」这类恒等规则能保护长词不被「北京→背景」拦腰截断。
    public func apply(_ text: String) -> String {
        let active = rules
            .filter { $0.enabled && !$0.wrong.isEmpty }
            .sorted { $0.wrong.count > $1.wrong.count }
        guard !active.isEmpty else { return text }

        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex
        outer: while index < text.endIndex {
            for rule in active where text[index...].hasPrefix(rule.wrong) {
                result += rule.right
                index = text.index(index, offsetBy: rule.wrong.count)
                continue outer
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    /// 给 LLM 纠错 prompt 用的词表（含已禁用规则之外的所有条目）
    public func glossaryPrompt() -> String {
        let active = rules.filter { $0.enabled && !$0.wrong.isEmpty }
        guard !active.isEmpty else { return "" }
        return active.map { "「\($0.wrong)」应为「\($0.right)」" }.joined(separator: "；")
    }
}
