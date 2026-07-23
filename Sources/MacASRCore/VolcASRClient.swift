import Foundation
import os

/// 火山「豆包流式语音识别大模型」v3 WebSocket 客户端。
/// 协议细节来源：官方文档 docs.volcengine.com/docs/6561/1354869
public struct VolcASRConfig {
    /// 新版控制台 API Key（单头鉴权，推荐）
    public var apiKey: String
    /// 旧版控制台 App ID + Access Token 鉴权
    public var appID: String
    public var accessToken: String
    /// 2.0 模型小时版 volc.seedasr.sauc.duration / 并发版 volc.seedasr.sauc.concurrent
    /// 1.0 模型小时版 volc.bigasr.sauc.duration / 并发版 volc.bigasr.sauc.concurrent
    public var resourceID: String
    /// bigmodel_async 为官方推荐的优化版双向流式（结果有变化才回包）
    public var endpoint: String
    public var modelName: String
    public var uid: String
    /// 热词（纠错集的正词直传给识别引擎，双向流式限 100 tokens）
    public var hotwords: [String]

    public init(
        apiKey: String,
        appID: String = "",
        accessToken: String = "",
        resourceID: String = "volc.seedasr.sauc.duration",
        endpoint: String = "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async",
        modelName: String = "bigmodel",
        uid: String = "macasr",
        hotwords: [String] = []
    ) {
        self.apiKey = apiKey
        self.appID = appID
        self.accessToken = accessToken
        self.resourceID = resourceID
        self.endpoint = endpoint
        self.modelName = modelName
        self.uid = uid
        self.hotwords = hotwords
    }
}

public enum VolcASRError: LocalizedError {
    case invalidEndpoint
    case connectionFailed(String)
    case serverError(code: UInt32, message: String)
    case timeout(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "ASR 服务地址无效"
        case .connectionFailed(let detail): return "连接语音服务失败：\(detail)"
        case .serverError(let code, let message): return "语音服务错误 \(code)：\(message)"
        case .timeout(let stage): return "语音服务超时（\(stage)）"
        }
    }
}

public final class VolcASRClient: NSObject, StreamingASR {
    public var onPartial: ((String) -> Void)?
    public var onDefinite: ((String) -> Void)?
    public var onError: ((Error) -> Void)?

    /// 服务端日志 ID（X-Tt-Logid），排查问题全靠它
    public private(set) var logID: String?

    private let config: VolcASRConfig
    private let log = Logger(subsystem: "com.macasr", category: "asr")

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?

    private let stateQueue = DispatchQueue(label: "com.macasr.asr")
    private var sequence: Int32 = 1
    private var committedUtterances = 0
    private var finished = false

    private var openContinuation: CheckedContinuation<Void, Error>?
    private var handshakeContinuation: CheckedContinuation<Void, Error>?
    private var finishContinuation: CheckedContinuation<Void, Error>?

    public init(config: VolcASRConfig) {
        self.config = config
    }

    // MARK: - StreamingASR

    public func start() async throws {
        guard let url = URL(string: config.endpoint) else { throw VolcASRError.invalidEndpoint }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        for (key, value) in buildHeaders() {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let sessionConfig = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: sessionConfig, delegate: self, delegateQueue: nil)
        self.session = session
        let task = session.webSocketTask(with: request)
        self.task = task

        // 1. 等 WebSocket 握手完成
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateQueue.async {
                self.openContinuation = continuation
                task.resume()
            }
        }

        logID = (task.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Tt-Logid")
        log.info("ASR 连接成功 logid=\(self.logID ?? "-", privacy: .public)")

        // 2. 发首包配置，等服务端确认响应后才算就绪（官方建议）
        let configJSON = try JSONSerialization.data(withJSONObject: buildRequestPayload())
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateQueue.async {
                self.handshakeContinuation = continuation
                self.sequence = 1
                self.startReceiveLoop()
                do {
                    let frame = try VolcProtocol.fullClientRequest(configJSON: configJSON, sequence: 1)
                    task.send(.data(frame)) { [weak self] error in
                        if let error {
                            self?.stateQueue.async { self?.failHandshake(error) }
                        }
                    }
                } catch {
                    self.failHandshake(error)
                }
                // bigmodel_async 理论上都会回确认包；兜底 2 秒后放行，别把会话卡死
                self.stateQueue.asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self, let pending = self.handshakeContinuation else { return }
                    self.handshakeContinuation = nil
                    self.log.warning("未等到配置确认响应，直接开始送音频")
                    pending.resume()
                }
            }
        }
    }

    public func send(audio: Data) {
        stateQueue.async {
            guard let task = self.task, !self.finished else { return }
            self.sequence += 1
            do {
                let frame = try VolcProtocol.audioRequest(pcm: audio, sequence: self.sequence, isLast: false)
                task.send(.data(frame)) { [weak self] error in
                    if let error { self?.stateQueue.async { self?.reportError(error) } }
                }
            } catch {
                self.reportError(error)
            }
        }
    }

    public func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateQueue.async {
                guard let task = self.task, !self.finished else {
                    continuation.resume()
                    return
                }
                self.finished = true
                self.finishContinuation = continuation
                self.sequence += 1
                do {
                    // 最后一包：空音频 + 负序号，通知服务端出终稿
                    let frame = try VolcProtocol.audioRequest(pcm: Data(), sequence: self.sequence, isLast: true)
                    task.send(.data(frame)) { [weak self] error in
                        if let error {
                            self?.stateQueue.async { self?.failFinish(error) }
                        }
                    }
                } catch {
                    self.failFinish(error)
                }
                // 兜底超时
                self.stateQueue.asyncAfter(deadline: .now() + 10) { [weak self] in
                    self?.failFinish(VolcASRError.timeout("等待终稿"))
                }
            }
        }
        teardown()
    }

    public func cancel() {
        stateQueue.async {
            self.finished = true
            self.openContinuation?.resume(throwing: CancellationError())
            self.openContinuation = nil
            self.handshakeContinuation?.resume(throwing: CancellationError())
            self.handshakeContinuation = nil
            self.finishContinuation?.resume(throwing: CancellationError())
            self.finishContinuation = nil
        }
        teardown()
    }

    // MARK: - 鉴权与配置

    private func buildHeaders() -> [String: String] {
        var headers: [String: String] = [
            "X-Api-Resource-Id": config.resourceID,
            "X-Api-Request-Id": UUID().uuidString,
            "X-Api-Connect-Id": UUID().uuidString,
            "X-Api-Sequence": "-1",
        ]
        if !config.apiKey.isEmpty {
            // 新版控制台：单头 API Key 鉴权
            headers["X-Api-Key"] = config.apiKey
        } else {
            // 旧版控制台：App ID + Access Token
            headers["X-Api-App-Key"] = config.appID
            headers["X-Api-Access-Key"] = config.accessToken
        }
        return headers
    }

    private func buildRequestPayload() -> [String: Any] {
        var request: [String: Any] = [
            "model_name": config.modelName,
            "enable_punc": true,
            "enable_itn": true,
            "show_utterances": true,
            "result_type": "full",
        ]
        if !config.hotwords.isEmpty {
            // 热词直传（优先级高于控制台词表）；双向流式限 100 tokens，截前 30 个词
            let words = config.hotwords.prefix(30).map { ["word": $0] }
            if let data = try? JSONSerialization.data(withJSONObject: ["hotwords": words]),
               let context = String(data: data, encoding: .utf8) {
                request["corpus"] = ["context": context]
            }
        }
        return [
            "user": ["uid": config.uid, "platform": "macOS"],
            "audio": [
                "format": "pcm",
                "codec": "raw",
                "rate": 16000,
                "bits": 16,
                "channel": 1,
            ],
            "request": request,
        ]
    }

    // MARK: - 接收

    private func startReceiveLoop() {
        guard let task else { return }
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard let self else { return }
                    if case .data(let data) = message {
                        self.stateQueue.async { self.handleServerFrame(data) }
                    }
                } catch {
                    guard let self else { return }
                    self.stateQueue.async {
                        if self.handshakeContinuation != nil {
                            self.failHandshake(VolcASRError.connectionFailed(error.localizedDescription))
                        } else if self.finishContinuation != nil {
                            self.failFinish(error)
                        } else if !self.finished {
                            self.reportError(VolcASRError.connectionFailed(error.localizedDescription))
                        }
                    }
                    return
                }
            }
        }
    }

    /// stateQueue 上执行
    private func handleServerFrame(_ data: Data) {
        do {
            let message = try VolcProtocol.parseServerMessage(data)
            switch message.type {
            case .serverError:
                let text = String(data: message.payload, encoding: .utf8) ?? ""
                let error = VolcASRError.serverError(code: message.errorCode ?? 0, message: text)
                log.error("服务端错误帧: code=\(message.errorCode ?? 0) \(text, privacy: .public)")
                if handshakeContinuation != nil {
                    failHandshake(error)
                } else if finishContinuation != nil {
                    failFinish(error)
                } else {
                    reportError(error)
                }
            case .fullServerResponse:
                if let pending = handshakeContinuation {
                    handshakeContinuation = nil
                    pending.resume()
                }
                handleResultPayload(message.payload)
                if message.isLast {
                    finishContinuation?.resume()
                    finishContinuation = nil
                }
            default:
                break
            }
        } catch {
            log.error("解析服务端帧失败: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// stateQueue 上执行
    private func handleResultPayload(_ payload: Data) {
        guard !payload.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let result = json["result"] as? [String: Any] else { return }

        let utterances = result["utterances"] as? [[String: Any]] ?? []
        if utterances.isEmpty {
            // 没有分句信息时的兜底：整段文本当中间结果
            if let text = result["text"] as? String, !text.isEmpty {
                onPartial?(text)
            }
            return
        }

        // result_type=full：utterances 是从头到当前的全量列表，definite 的数量单调递增
        let definite = utterances.filter { $0["definite"] as? Bool == true }
        if definite.count > committedUtterances {
            for item in definite[committedUtterances...] {
                if let text = item["text"] as? String, !text.isEmpty {
                    onDefinite?(text)
                }
            }
            committedUtterances = definite.count
        }
        let interim = utterances
            .filter { !($0["definite"] as? Bool == true) }
            .compactMap { $0["text"] as? String }
            .joined()
        onPartial?(interim)
    }

    // MARK: - 收尾

    /// stateQueue 上执行
    private func failHandshake(_ error: Error) {
        handshakeContinuation?.resume(throwing: error)
        handshakeContinuation = nil
    }

    /// stateQueue 上执行
    private func failFinish(_ error: Error) {
        finishContinuation?.resume(throwing: error)
        finishContinuation = nil
    }

    /// stateQueue 上执行
    private func reportError(_ error: Error) {
        guard !finished else { return }
        finished = true
        onError?(error)
    }

    private func teardown() {
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }
}

extension VolcASRClient: URLSessionWebSocketDelegate {
    public func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        stateQueue.async {
            self.openContinuation?.resume()
            self.openContinuation = nil
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        stateQueue.async {
            if let continuation = self.openContinuation {
                let status = (task.response as? HTTPURLResponse)?.statusCode
                let logid = (task.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Tt-Logid") ?? "-"
                let detail = "HTTP \(status.map(String.init) ?? "-") logid=\(logid) \(error?.localizedDescription ?? "")"
                continuation.resume(throwing: VolcASRError.connectionFailed(detail))
                self.openContinuation = nil
            }
        }
    }
}
