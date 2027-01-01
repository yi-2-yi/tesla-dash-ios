import Foundation
#if canImport(zlib)
import zlib
#elseif canImport(CZlib)
import CZlib
#endif

public enum ZlibError: Error, Equatable, Sendable {
    case invalidHeader
    case inflateFailed(Int32)
    case outputLimitExceeded
    case unavailableOnPlatform
}

/// RFC 1950 zlib decompressor with strict decompressed size cap.
/// Required for Tesla 2026.44+ firmware `GetVehicleData{getDriveState}` BLE replies when
/// `FLAG_SUPPORTS_COMPRESSION_ZLIB` (0x10) is advertised alongside `FLAG_ENCRYPT_RESPONSE` (0x02)
/// so responses carrying growing monthly mileage history do not hit `RESPONSE_MTU_EXCEEDED`.
public enum ZlibDecompressor {
    public static let defaultMaxInflatedBytes = 65_536

    public static func inflateRFC1950(_ compressed: Data, maxOutputBytes: Int = defaultMaxInflatedBytes) throws -> Data {
        guard compressed.count >= 6 else {
            throw ZlibError.invalidHeader
        }
        // RFC 1950 header validation: CMF/FLG check ((CMF*256 + FLG) % 31 == 0) and CM == 8 (deflate)
        let cmf = UInt16(compressed[compressed.startIndex])
        let flg = UInt16(compressed[compressed.startIndex + 1])
        guard (cmf & 0x0F) == 8, ((cmf << 8) | flg) % 31 == 0 else {
            throw ZlibError.invalidHeader
        }

        #if canImport(zlib) || canImport(CZlib)
        var stream = z_stream()
        let initStatus = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw ZlibError.inflateFailed(initStatus)
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 4096
        var outChunk = [UInt8](repeating: 0, count: chunkSize)

        let status: Int32 = compressed.withUnsafeBytes { rawIn -> Int32 in
            guard let basePtr = rawIn.bindMemory(to: Bytef.self).baseAddress else {
                return Z_DATA_ERROR
            }
            stream.next_in = UnsafeMutablePointer(mutating: basePtr)
            stream.avail_in = uInt(compressed.count)

            while true {
                let produced: Int32 = outChunk.withUnsafeMutableBytes { rawOut -> Int32 in
                    guard let outPtr = rawOut.bindMemory(to: Bytef.self).baseAddress else {
                        return Z_BUF_ERROR
                    }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    return zlib.inflate(&stream, Z_NO_FLUSH)
                }

                let have = chunkSize - Int(stream.avail_out)
                if have > 0 {
                    if output.count + have > maxOutputBytes {
                        return Z_MEM_ERROR
                    }
                    output.append(contentsOf: outChunk[0..<have])
                }

                if produced == Z_STREAM_END {
                    return Z_STREAM_END
                }
                if produced != Z_OK {
                    return produced
                }
            }
        }

        if status == Z_MEM_ERROR {
            throw ZlibError.outputLimitExceeded
        }
        guard status == Z_STREAM_END else {
            throw ZlibError.inflateFailed(status)
        }
        return output
        #else
        throw ZlibError.unavailableOnPlatform
        #endif
    }
}
