import Foundation
import AVFoundation

/// 麦克风采集：AVAudioEngine 原生格式 → 16kHz/16bit/单声道 PCM，
/// 按固定时长切块回调（火山推荐 100–200ms 一包）。
public final class AudioCapture {
    /// 每块 PCM 数据（16k/16bit/mono，200ms = 6400 字节）
    public var onChunk: ((Data) -> Void)?
    /// 归一化音量电平 0...1，用于面板波形动效（主线程回调）
    public var onLevel: ((Float) -> Void)?

    public static let sampleRate = 16000
    public static let chunkBytes = 6400 // 200ms

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private var pending = Data()
    private let queue = DispatchQueue(label: "com.macasr.audio")
    private var running = false

    public init() {}

    public enum CaptureError: LocalizedError {
        case permissionDenied
        case converterUnavailable

        public var errorDescription: String? {
            switch self {
            case .permissionDenied: return "没有麦克风权限，请在 系统设置 → 隐私与安全性 → 麦克风 中允许"
            case .converterUnavailable: return "无法创建音频格式转换器"
            }
        }
    }

    public static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    public func start() async throws {
        // 同一个 bus 装两次 tap 会抛 ObjC 异常直接崩进程，这里必须挡住
        guard !running else { return }
        guard await Self.requestPermission() else { throw CaptureError.permissionDenied }
        guard !running else { return } // 等权限期间可能已经被另一路启动

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw CaptureError.converterUnavailable
        }
        self.converter = converter
        pending.removeAll()

        // 100ms 一个 tap buffer
        let tapFrames = AVAudioFrameCount(inputFormat.sampleRate / 10)
        input.installTap(onBus: 0, bufferSize: tapFrames, format: inputFormat) { [weak self] buffer, _ in
            self?.queue.async { self?.process(buffer) }
        }

        engine.prepare()
        try engine.start()
        running = true
    }

    /// 停止采集并把不足一块的尾巴数据也发出去
    public func stop() {
        guard running else { return }
        running = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        queue.sync {
            if !pending.isEmpty {
                onChunk?(pending)
                pending.removeAll()
            }
        }
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard running, let converter else { return }

        // 电平：源缓冲区 RMS → 对数归一
        if let floatData = buffer.floatChannelData {
            let frames = Int(buffer.frameLength)
            if frames > 0 {
                var sum: Float = 0
                let samples = floatData[0]
                for i in 0..<frames { sum += samples[i] * samples[i] }
                let rms = sqrt(sum / Float(frames))
                let db = 20 * log10(max(rms, 1e-7))
                let level = max(0, min(1, (db + 50) / 50)) // -50dB..0dB → 0..1
                DispatchQueue.main.async { [onLevel] in onLevel?(level) }
            }
        }

        // 重采样到 16k/16bit/mono
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, out.frameLength > 0,
              let int16Data = out.int16ChannelData else { return }

        pending.append(Data(bytes: int16Data[0], count: Int(out.frameLength) * 2))
        while pending.count >= Self.chunkBytes {
            let chunk = pending.prefix(Self.chunkBytes)
            pending.removeFirst(Self.chunkBytes)
            onChunk?(Data(chunk))
        }
    }
}
