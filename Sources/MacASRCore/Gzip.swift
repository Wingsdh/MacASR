import Foundation
import Compression

/// 火山 v3 协议要求 payload 用 gzip 压缩。
/// Apple 的 Compression 框架只提供 raw deflate（COMPRESSION_ZLIB），
/// 这里手动补上 gzip 的 header / CRC32 / ISIZE 封装。
public enum Gzip {
    public enum GzipError: Error {
        case compressFailed
        case notGzip
        case corrupted
    }

    // MARK: - 压缩

    public static func compress(_ data: Data) throws -> Data {
        var out = Data()
        // gzip header: magic + deflate + no flags + mtime 0 + XFL 0 + OS unknown(255)
        out.append(contentsOf: [0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff])
        out.append(try rawDeflate(data))
        var crc = crc32(data).littleEndian
        withUnsafeBytes(of: &crc) { out.append(contentsOf: $0) }
        var isize = UInt32(truncatingIfNeeded: data.count).littleEndian
        withUnsafeBytes(of: &isize) { out.append(contentsOf: $0) }
        return out
    }

    // MARK: - 解压

    public static func decompress(_ data: Data) throws -> Data {
        guard data.count >= 18, data[data.startIndex] == 0x1f, data[data.startIndex + 1] == 0x8b else {
            throw GzipError.notGzip
        }
        let flg = data[data.startIndex + 3]
        var offset = 10
        // FEXTRA
        if flg & 0x04 != 0 {
            guard data.count > offset + 2 else { throw GzipError.corrupted }
            let xlen = Int(data[data.startIndex + offset]) | Int(data[data.startIndex + offset + 1]) << 8
            offset += 2 + xlen
        }
        // FNAME / FCOMMENT: 跳过 NUL 结尾字符串
        for flag: UInt8 in [0x08, 0x10] where flg & flag != 0 {
            while offset < data.count, data[data.startIndex + offset] != 0 { offset += 1 }
            offset += 1
        }
        // FHCRC
        if flg & 0x02 != 0 { offset += 2 }
        guard data.count >= offset + 8 else { throw GzipError.corrupted }

        // trailer = CRC32(4B) + ISIZE(4B)，都是小端
        let isize = data.suffix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian
        let deflated = data.dropFirst(offset).dropLast(8)
        if isize == 0 { return Data() }
        return try rawInflate(Data(deflated), expectedSize: Int(isize))
    }

    // MARK: - raw deflate / inflate

    private static func rawDeflate(_ data: Data) throws -> Data {
        if data.isEmpty {
            // 空输入的合法 deflate 流（final empty stored block）
            return Data([0x03, 0x00])
        }
        let dstCapacity = data.count + max(64, data.count / 16)
        var dst = Data(count: dstCapacity)
        let written = dst.withUnsafeMutableBytes { dstPtr in
            data.withUnsafeBytes { srcPtr in
                compression_encode_buffer(
                    dstPtr.bindMemory(to: UInt8.self).baseAddress!, dstCapacity,
                    srcPtr.bindMemory(to: UInt8.self).baseAddress!, data.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw GzipError.compressFailed }
        dst.removeSubrange(written..<dst.count)
        return dst
    }

    private static func rawInflate(_ data: Data, expectedSize: Int) throws -> Data {
        var dst = Data(count: expectedSize)
        let written = dst.withUnsafeMutableBytes { dstPtr in
            data.withUnsafeBytes { srcPtr in
                compression_decode_buffer(
                    dstPtr.bindMemory(to: UInt8.self).baseAddress!, expectedSize,
                    srcPtr.bindMemory(to: UInt8.self).baseAddress!, data.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { throw GzipError.corrupted }
        return dst
    }

    // MARK: - CRC32

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1 == 1) ? (0xedb88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8)
        }
        return crc ^ 0xffffffff
    }
}
