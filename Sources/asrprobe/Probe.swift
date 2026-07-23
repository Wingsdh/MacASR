import Foundation
import MacASRCore

/// 命令行探针：把一个 16k/16bit/mono 的 wav（或裸 pcm）流式送给火山识别，打印过程和终稿。
/// 用法：
///   swift run asrprobe --key <API_KEY> --file test.wav [--realtime]
///   也可用环境变量 VOLC_API_KEY / VOLC_APP_ID / VOLC_TOKEN / VOLC_RESOURCE_ID
@main
struct Probe {
    static func main() async {
        let env = ProcessInfo.processInfo.environment
        var apiKey = env["VOLC_API_KEY"] ?? ""
        var appID = env["VOLC_APP_ID"] ?? ""
        var token = env["VOLC_TOKEN"] ?? ""
        var resourceID = env["VOLC_RESOURCE_ID"] ?? "volc.bigasr.sauc.duration"
        var endpoint = env["VOLC_ENDPOINT"] ?? "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel"
        var file: String?
        var realtime = false

        var args = Array(CommandLine.arguments.dropFirst())
        while !args.isEmpty {
            let arg = args.removeFirst()
            switch arg {
            case "--key": apiKey = args.isEmpty ? "" : args.removeFirst()
            case "--app-id": appID = args.isEmpty ? "" : args.removeFirst()
            case "--token": token = args.isEmpty ? "" : args.removeFirst()
            case "--resource": resourceID = args.isEmpty ? "" : args.removeFirst()
            case "--endpoint": endpoint = args.isEmpty ? "" : args.removeFirst()
            case "--file": file = args.isEmpty ? nil : args.removeFirst()
            case "--realtime": realtime = true
            default:
                print("未知参数: \(arg)")
                exit(64)
            }
        }

        guard let file else {
            print("""
            用法: asrprobe --key <API_KEY> --file <16k16bit单声道wav或pcm> [--realtime]
            生成测试音频:
              say -v Tingting -o /tmp/probe.aiff "今天天气不错，我们来测试一下语音识别。"
              afconvert -f WAVE -d LEI16@16000 -c 1 /tmp/probe.aiff /tmp/probe.wav
            """)
            exit(64)
        }
        guard !apiKey.isEmpty || (!appID.isEmpty && !token.isEmpty) else {
            print("缺少凭证：--key 或 (--app-id + --token)")
            exit(64)
        }

        guard let raw = FileManager.default.contents(atPath: file) else {
            print("读不到文件: \(file)")
            exit(66)
        }
        let pcm = extractPCM(raw)
        print("📤 音频 \(pcm.count) 字节（约 \(String(format: "%.1f", Double(pcm.count) / 32000)) 秒）")

        let client = VolcASRClient(config: VolcASRConfig(
            apiKey: apiKey, appID: appID, accessToken: token,
            resourceID: resourceID, endpoint: endpoint))

        var finalText = ""
        client.onPartial = { text in
            if !text.isEmpty { print("〰️  \(text)") }
        }
        client.onDefinite = { text in
            finalText += text
            print("✅ \(text)")
        }
        client.onError = { error in
            print("❌ \(error.localizedDescription)")
            exit(2)
        }

        do {
            try await client.start()
            print("🔗 已连接 logid=\(client.logID ?? "-")")

            var offset = 0
            let chunk = AudioCapture.chunkBytes
            while offset < pcm.count {
                let end = min(offset + chunk, pcm.count)
                client.send(audio: pcm.subdata(in: offset..<end))
                offset = end
                try await Task.sleep(nanoseconds: realtime ? 200_000_000 : 15_000_000)
            }
            try await client.finish()
            print("\n=== 终稿 ===\n\(finalText)")
            exit(0)
        } catch {
            print("❌ \(error.localizedDescription)")
            exit(2)
        }
    }

    /// wav 就抠出 data chunk，其他当裸 pcm
    static func extractPCM(_ data: Data) -> Data {
        guard data.count > 44,
              data.prefix(4) == Data("RIFF".utf8),
              data.subdata(in: 8..<12) == Data("WAVE".utf8) else {
            return data
        }
        var offset = 12
        while offset + 8 <= data.count {
            let chunkID = data.subdata(in: offset..<offset + 4)
            let size = data.subdata(in: offset + 4..<offset + 8)
                .withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian
            if chunkID == Data("data".utf8) {
                let start = offset + 8
                let end = min(start + Int(size), data.count)
                return data.subdata(in: start..<end)
            }
            offset += 8 + Int(size) + (Int(size) % 2)
        }
        return data
    }
}
