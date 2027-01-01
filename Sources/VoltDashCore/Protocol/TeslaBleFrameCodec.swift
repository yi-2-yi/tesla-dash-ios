import Foundation

/// Tesla BLE 2-byte big-endian length-prefixed framing codec.
/// Matches `teslamotors/vehicle-command` BLE transport with 1-second stale partial frame discard.
public final class TeslaBleFrameDecoder: @unchecked Sendable {
    public static let maxFrameLength = 1024
    public static let stalePartialTimeout: TimeInterval = 1.0

    private let lock = NSLock()
    private var buffer = Data()
    private var lastChunkTime: Date?

    public init() {}

    /// Encodes a serialized `RoutableMessage` into a 2-byte big-endian framed packet,
    /// optionally chunked for BLE ATT MTU write limits.
    public static func encodeFramed(_ payload: Data, maxChunkSize: Int = 20) -> [Data] {
        var framed = Data(capacity: 2 + payload.count)
        let length = UInt16(payload.count)
        framed.append(UInt8((length >> 8) & 0xFF))
        framed.append(UInt8(length & 0xFF))
        framed.append(payload)

        guard maxChunkSize > 0, framed.count > maxChunkSize else {
            return [framed]
        }

        var chunks: [Data] = []
        var idx = 0
        while idx < framed.count {
            let end = min(idx + maxChunkSize, framed.count)
            chunks.append(framed.subdata(in: idx..<end))
            idx = end
        }
        return chunks
    }

    /// Feeds an incoming BLE RX notification chunk and returns any complete decoded message payloads.
    public func append(chunk: Data, now: Date = .now) -> [Data] {
        lock.withLock {
            if let last = lastChunkTime, now.timeIntervalSince(last) > Self.stalePartialTimeout, !buffer.isEmpty {
                buffer.removeAll(keepingCapacity: true)
            }
            lastChunkTime = now
            buffer.append(chunk)

            var frames: [Data] = []
            while buffer.count >= 2 {
                let expectedLen = (Int(buffer[buffer.startIndex]) << 8) | Int(buffer[buffer.startIndex + 1])
                if expectedLen == 0 || expectedLen > Self.maxFrameLength {
                    buffer.removeAll(keepingCapacity: true)
                    break
                }
                guard buffer.count >= 2 + expectedLen else {
                    break
                }
                let payload = buffer.subdata(in: (buffer.startIndex + 2)..<(buffer.startIndex + 2 + expectedLen))
                buffer.removeFirst(2 + expectedLen)
                frames.append(payload)
            }
            return frames
        }
    }

    public func reset() {
        lock.withLock {
            buffer.removeAll(keepingCapacity: false)
            lastChunkTime = nil
        }
    }
}
