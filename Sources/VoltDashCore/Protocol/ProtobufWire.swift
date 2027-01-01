import Foundation

/// Minimal, zero-dependency, spec-compliant Protocol Buffers (proto3) wire encoder/decoder.
/// Used to serialize strict read-only Tesla BLE requests and decode VehicleData / VCSEC responses
/// without requiring external SwiftProtobuf codegen plugins.
public enum ProtobufWireType: UInt32, Sendable {
    case varint = 0
    case fixed64 = 1
    case lengthDelimited = 2
    case fixed32 = 5
}

public enum ProtobufValue: Equatable, Sendable {
    case varint(UInt64)
    case fixed64(UInt64)
    case bytes(Data)
    case fixed32(UInt32)

    public var int32Value: Int32? {
        guard case .varint(let v) = self else { return nil }
        return Int32(bitPattern: UInt32(truncatingIfNeeded: v))
    }

    public var uint32Value: UInt32? {
        switch self {
        case .varint(let v): return UInt32(truncatingIfNeeded: v)
        case .fixed32(let v): return v
        default: return nil
        }
    }

    public var uint64Value: UInt64? {
        switch self {
        case .varint(let v): return v
        case .fixed64(let v): return v
        default: return nil
        }
    }

    public var boolValue: Bool? {
        guard case .varint(let v) = self else { return nil }
        return v != 0
    }

    public var floatValue: Float? {
        guard case .fixed32(let bits) = self else { return nil }
        return Float(bitPattern: bits)
    }

    public var doubleValue: Double? {
        guard case .fixed64(let bits) = self else { return nil }
        return Double(bitPattern: bits)
    }

    public var stringValue: String? {
        guard case .bytes(let data) = self else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public var dataValue: Data? {
        guard case .bytes(let data) = self else { return nil }
        return data
    }
}

public enum ProtobufError: Error, Equatable, Sendable {
    case truncated
    case invalidVarint
    case unsupportedWireType(UInt32)
}

public struct ProtobufWriter: Sendable {
    public private(set) var data = Data()

    public init() {}

    public mutating func writeVarint(tag: UInt32, value: UInt64) {
        writeKey(tag: tag, wireType: .varint)
        appendVarint(value)
    }

    public mutating func writeUInt32(tag: UInt32, value: UInt32) {
        writeVarint(tag: tag, value: UInt64(value))
    }

    public mutating func writeBool(tag: UInt32, value: Bool) {
        writeVarint(tag: tag, value: value ? 1 : 0)
    }

    public mutating func writeFixed32(tag: UInt32, value: UInt32) {
        writeKey(tag: tag, wireType: .fixed32)
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public mutating func writeBytes(tag: UInt32, value: Data) {
        writeKey(tag: tag, wireType: .lengthDelimited)
        appendVarint(UInt64(value.count))
        data.append(value)
    }

    public mutating func writeMessage(tag: UInt32, _ build: (inout ProtobufWriter) -> Void) {
        var child = ProtobufWriter()
        build(&child)
        writeBytes(tag: tag, value: child.data)
    }

    public mutating func writeEmptyMessage(tag: UInt32) {
        writeBytes(tag: tag, value: Data())
    }

    private mutating func writeKey(tag: UInt32, wireType: ProtobufWireType) {
        let key = (UInt64(tag) << 3) | UInt64(wireType.rawValue)
        appendVarint(key)
    }

    private mutating func appendVarint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }
}

public struct ProtobufReader: Sendable {
    private let bytes: [UInt8]
    private var offset: Int = 0

    public init(data: Data) {
        self.bytes = Array(data)
    }

    public var isAtEnd: Bool {
        offset >= bytes.count
    }

    public mutating func nextField() throws -> (tag: UInt32, wire: ProtobufWireType, value: ProtobufValue)? {
        guard offset < bytes.count else { return nil }
        let key = try readVarint()
        let wireRaw = UInt32(key & 0x07)
        let tag = UInt32(key >> 3)

        guard let wire = ProtobufWireType(rawValue: wireRaw) else {
            throw ProtobufError.unsupportedWireType(wireRaw)
        }

        switch wire {
        case .varint:
            let v = try readVarint()
            return (tag, wire, .varint(v))
        case .fixed64:
            guard offset + 8 <= bytes.count else { throw ProtobufError.truncated }
            var v: UInt64 = 0
            for i in 0..<8 {
                v |= UInt64(bytes[offset + i]) << (i * 8)
            }
            offset += 8
            return (tag, wire, .fixed64(v))
        case .lengthDelimited:
            let length = Int(try readVarint())
            guard length >= 0, offset + length <= bytes.count else { throw ProtobufError.truncated }
            let slice = Data(bytes[offset..<(offset + length)])
            offset += length
            return (tag, wire, .bytes(slice))
        case .fixed32:
            guard offset + 4 <= bytes.count else { throw ProtobufError.truncated }
            var v: UInt32 = 0
            for i in 0..<4 {
                v |= UInt32(bytes[offset + i]) << (i * 8)
            }
            offset += 4
            return (tag, wire, .fixed32(v))
        }
    }

    private mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while offset < bytes.count {
            let byte = bytes[offset]
            offset += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift >= 64 {
                throw ProtobufError.invalidVarint
            }
        }
        throw ProtobufError.truncated
    }
}
