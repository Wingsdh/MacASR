import XCTest
@testable import MacASRCore

final class GzipTests: XCTestCase {
    func testRoundtrip() throws {
        for size in [0, 1, 100, 6400, 100_000] {
            let original = Data((0..<size).map { _ in UInt8.random(in: 0...255) })
            let compressed = try Gzip.compress(original)
            let decompressed = try Gzip.decompress(compressed)
            XCTAssertEqual(decompressed, original, "size=\(size)")
        }
    }

    func testRoundtripText() throws {
        let text = String(repeating: "今天天气不错，我们来测试一下语音识别。", count: 50)
        let data = Data(text.utf8)
        XCTAssertEqual(try Gzip.decompress(try Gzip.compress(data)), data)
        // 压缩应当真的在压
        XCTAssertLessThan(try Gzip.compress(data).count, data.count / 2)
    }

    func testRejectsGarbage() {
        XCTAssertThrowsError(try Gzip.decompress(Data([0x00, 0x01, 0x02])))
    }
}

final class VolcProtocolTests: XCTestCase {
    func testFullClientRequestFrame() throws {
        let json = Data(#"{"request":{"model_name":"bigmodel"}}"#.utf8)
        let frame = try VolcProtocol.fullClientRequest(configJSON: json, sequence: 1)
        let bytes = [UInt8](frame)

        XCTAssertEqual(bytes[0], 0x11)
        XCTAssertEqual(bytes[1], 0b0001_0001) // full client request + pos sequence
        XCTAssertEqual(bytes[2], 0b0001_0001) // JSON + gzip
        // sequence = 1 (BE)
        XCTAssertEqual(Array(bytes[4..<8]), [0, 0, 0, 1])
        // payload size 一致
        let size = Int(bytes[8]) << 24 | Int(bytes[9]) << 16 | Int(bytes[10]) << 8 | Int(bytes[11])
        XCTAssertEqual(size, frame.count - 12)
        // payload 解压回原 JSON
        XCTAssertEqual(try Gzip.decompress(frame.subdata(in: 12..<frame.count)), json)
    }

    func testLastAudioFrameHasNegativeSequence() throws {
        let frame = try VolcProtocol.audioRequest(pcm: Data(count: 320), sequence: 7, isLast: true)
        let bytes = [UInt8](frame)
        XCTAssertEqual(bytes[1], 0b0010_0011) // audio only + neg sequence
        XCTAssertEqual(bytes[2] >> 4, 0)      // 音频不标 JSON
        let seq = Int32(bitPattern: UInt32(bytes[4]) << 24 | UInt32(bytes[5]) << 16 | UInt32(bytes[6]) << 8 | UInt32(bytes[7]))
        XCTAssertEqual(seq, -7)
    }

    func testParseServerResponse() throws {
        let json = Data(#"{"result":{"text":"你好","utterances":[{"text":"你好","definite":true}]}}"#.utf8)
        let payload = try Gzip.compress(json)
        var frame = Data([0x11, 0b1001_0001, 0b0001_0001, 0x00])
        var seq = UInt32(5).bigEndian
        withUnsafeBytes(of: &seq) { frame.append(contentsOf: $0) }
        var size = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &size) { frame.append(contentsOf: $0) }
        frame.append(payload)

        let message = try VolcProtocol.parseServerMessage(frame)
        XCTAssertEqual(message.type, .fullServerResponse)
        XCTAssertEqual(message.sequence, 5)
        XCTAssertFalse(message.isLast)
        XCTAssertEqual(message.payload, json)
    }

    func testParseLastServerResponse() throws {
        let payload = try Gzip.compress(Data("{}".utf8))
        var frame = Data([0x11, 0b1001_0011, 0b0001_0001, 0x00])
        var seq = UInt32(bitPattern: Int32(-3)).bigEndian
        withUnsafeBytes(of: &seq) { frame.append(contentsOf: $0) }
        var size = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &size) { frame.append(contentsOf: $0) }
        frame.append(payload)

        let message = try VolcProtocol.parseServerMessage(frame)
        XCTAssertTrue(message.isLast)
        XCTAssertEqual(message.sequence, -3)
    }

    func testParseErrorFrame() throws {
        let payload = try Gzip.compress(Data(#"{"error":"invalid token"}"#.utf8))
        var frame = Data([0x11, 0b1111_0000, 0b0001_0001, 0x00])
        var code = UInt32(45000001).bigEndian
        withUnsafeBytes(of: &code) { frame.append(contentsOf: $0) }
        var size = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &size) { frame.append(contentsOf: $0) }
        frame.append(payload)

        let message = try VolcProtocol.parseServerMessage(frame)
        XCTAssertEqual(message.type, .serverError)
        XCTAssertEqual(message.errorCode, 45000001)
        XCTAssertEqual(String(data: message.payload, encoding: .utf8), #"{"error":"invalid token"}"#)
    }

    func testTruncatedFrameThrows() {
        XCTAssertThrowsError(try VolcProtocol.parseServerMessage(Data([0x11, 0x91])))
    }
}

final class CorrectionTests: XCTestCase {
    private func makeStore(rules: [CorrectionRule]) -> CorrectionStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macasr-tests-\(UUID().uuidString)")
        let store = CorrectionStore(directory: dir)
        store.rules = rules
        return store
    }

    func testLongestRuleWins() {
        let store = makeStore(rules: [
            CorrectionRule(wrong: "北京", right: "背景"),
            CorrectionRule(wrong: "北京大学", right: "北京大学"),
        ])
        XCTAssertEqual(store.apply("我在北京大学附近的北京烤鸭店"), "我在北京大学附近的背景烤鸭店")
    }

    func testDisabledRuleSkipped() {
        let store = makeStore(rules: [
            CorrectionRule(wrong: "马克", right: "Mark", enabled: false),
        ])
        XCTAssertEqual(store.apply("马克你好"), "马克你好")
    }

    func testGlossaryPrompt() {
        let store = makeStore(rules: [
            CorrectionRule(wrong: "语音时别", right: "语音识别"),
            CorrectionRule(wrong: "废话", right: "费话", enabled: false),
        ])
        XCTAssertEqual(store.glossaryPrompt(), "「语音时别」应为「语音识别」")
    }

    func testPersistence() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macasr-tests-\(UUID().uuidString)")
        let store = CorrectionStore(directory: dir)
        store.rules = [CorrectionRule(wrong: "阿", right: "啊")]
        let reloaded = CorrectionStore(directory: dir)
        XCTAssertEqual(reloaded.rules.count, 1)
        XCTAssertEqual(reloaded.rules[0].wrong, "阿")
    }
}

final class ArkClientTests: XCTestCase {
    func testStripCodeFence() {
        XCTAssertEqual(ArkClient.stripDecorations("```\n你好，世界。\n```"), "你好，世界。")
    }

    func testStripWrappingQuotes() {
        XCTAssertEqual(ArkClient.stripDecorations("“你好。”"), "你好。")
    }

    func testKeepInnerQuotes() {
        let text = "他说“你好”，然后说“再见”。"
        XCTAssertEqual(ArkClient.stripDecorations(text), text)
    }

    func testPlainTextUntouched(){
        XCTAssertEqual(ArkClient.stripDecorations(" 早上好。\n"), "早上好。")
    }
}
