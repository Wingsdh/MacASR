import Foundation

/// 火山 v3 语音二进制 WebSocket 协议的封包/解包。
/// 帧结构：
///   4 字节 header：
///     byte0 = 协议版本(4bit) | header大小(4bit，单位 4 字节)
///     byte1 = 消息类型(4bit) | 标志位(4bit)
///     byte2 = 序列化方式(4bit) | 压缩方式(4bit)
///     byte3 = 保留
///   [4 字节 sequence（int32 BE，标志位含 sequence 时存在；负值表示最后一包）]
///   4 字节 payload size（uint32 BE；error 帧此位置是错误码，其后才是 size）
///   payload（gzip 压缩）
public enum VolcProtocol {

    public enum MessageType: UInt8 {
        case fullClientRequest = 0b0001
        case audioOnlyRequest = 0b0010
        case fullServerResponse = 0b1001
        case serverError = 0b1111
    }

    public enum Flags {
        public static let none: UInt8 = 0b0000
        public static let posSequence: UInt8 = 0b0001 // 携带正序号
        public static let lastNoSeq: UInt8 = 0b0010   // 最后一包（无序号）
        public static let negSequence: UInt8 = 0b0011 // 最后一包（负序号）
    }

    static let serializationJSON: UInt8 = 0b0001
    static let serializationNone: UInt8 = 0b0000
    static let compressionGzip: UInt8 = 0b0001

    // MARK: - 封包

    private static func header(type: MessageType, flags: UInt8, serialization: UInt8) -> Data {
        Data([
            0x11, // 协议版本 1，header 大小 1×4 字节
            type.rawValue << 4 | flags,
            serialization << 4 | compressionGzip,
            0x00,
        ])
    }

    private static func appendBE(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    /// 首包：识别配置 JSON
    public static func fullClientRequest(configJSON: Data, sequence: Int32) throws -> Data {
        let payload = try Gzip.compress(configJSON)
        var frame = header(type: .fullClientRequest, flags: Flags.posSequence, serialization: serializationJSON)
        appendBE(UInt32(bitPattern: sequence), to: &frame)
        appendBE(UInt32(payload.count), to: &frame)
        frame.append(payload)
        return frame
    }

    /// 音频包；isLast 时 sequence 取负值
    public static func audioRequest(pcm: Data, sequence: Int32, isLast: Bool) throws -> Data {
        let payload = try Gzip.compress(pcm)
        let flags = isLast ? Flags.negSequence : Flags.posSequence
        let seq = isLast ? -abs(sequence) : sequence
        var frame = header(type: .audioOnlyRequest, flags: flags, serialization: serializationNone)
        appendBE(UInt32(bitPattern: seq), to: &frame)
        appendBE(UInt32(payload.count), to: &frame)
        frame.append(payload)
        return frame
    }

    // MARK: - 解包

    public struct ServerMessage {
        public var type: MessageType
        public var flags: UInt8
        public var sequence: Int32?
        public var errorCode: UInt32?
        /// 已解压的 payload
        public var payload: Data

        /// 服务端标记这是最后一个响应
        public var isLast: Bool {
            flags & 0b0010 != 0
        }
    }

    public enum ProtocolError: LocalizedError {
        case truncated
        case unknownMessageType(UInt8)

        public var errorDescription: String? {
            switch self {
            case .truncated: return "服务端帧不完整"
            case .unknownMessageType(let t): return "未知的服务端消息类型 0b\(String(t, radix: 2))"
            }
        }
    }

    public static func parseServerMessage(_ data: Data) throws -> ServerMessage {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { throw ProtocolError.truncated }

        let headerSize = Int(bytes[0] & 0x0f) * 4
        let typeRaw = bytes[1] >> 4
        let flags = bytes[1] & 0x0f
        let compression = bytes[2] & 0x0f
        guard let type = MessageType(rawValue: typeRaw) else {
            throw ProtocolError.unknownMessageType(typeRaw)
        }
        guard bytes.count >= headerSize else { throw ProtocolError.truncated }

        var offset = headerSize
        func readUInt32() throws -> UInt32 {
            guard bytes.count >= offset + 4 else { throw ProtocolError.truncated }
            let v = UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
                | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
            offset += 4
            return v
        }

        var sequence: Int32?
        var errorCode: UInt32?

        switch type {
        case .fullServerResponse:
            if flags & 0b0001 != 0 || flags == Flags.negSequence {
                sequence = Int32(bitPattern: try readUInt32())
            }
        case .serverError:
            errorCode = try readUInt32()
        default:
            break
        }

        let size = try readUInt32()
        guard bytes.count >= offset + Int(size) else { throw ProtocolError.truncated }
        var payload = data.subdata(in: data.startIndex + offset..<data.startIndex + offset + Int(size))
        if compression == compressionGzip, !payload.isEmpty {
            payload = try Gzip.decompress(payload)
        }

        return ServerMessage(type: type, flags: flags, sequence: sequence, errorCode: errorCode, payload: payload)
    }
}
