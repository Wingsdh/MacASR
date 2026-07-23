import Foundation

/// 流式语音识别客户端的抽象：AppState 只依赖这个协议，方便换实现/写测试桩。
public protocol StreamingASR: AnyObject {
    /// 当前句的中间结果（会被后续结果覆盖）
    var onPartial: ((String) -> Void)? { get set }
    /// 确定下来的句子片段（不会再变，可以直接上屏）
    var onDefinite: ((String) -> Void)? { get set }
    /// 致命错误（连接断开、鉴权失败等）
    var onError: ((Error) -> Void)? { get set }

    /// 建立连接并完成首包握手；返回即代表可以开始送音频
    func start() async throws
    /// 送一块 16k/16bit/mono PCM
    func send(audio: Data)
    /// 发送最后一包并等服务端吐出全部确定结果；返回后连接已关闭
    func finish() async throws
    /// 立即中断，丢弃未完成的结果
    func cancel()
}
