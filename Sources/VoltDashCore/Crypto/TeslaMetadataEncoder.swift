import Foundation
import CryptoKit

/// Canonical TLV metadata serializer implementing Tesla Vehicle Command Protocol's
/// AAD & HMAC metadata specification (tags sorted ascending, terminated by 0xFF).
public struct TeslaMetadataEncoder: Sendable {
    private var buffer = Data()
    private var lastTag: Int = -1

    public init() {}

    @discardableResult
    public mutating func add(_ tag: TeslaSignatureTag, value: Data) -> Self {
        let tagInt = Int(tag.rawValue)
        precondition(tagInt >= lastTag, "Metadata tags must be added in ascending order")
        precondition(value.count <= 255, "Metadata value exceeds 255 bytes")
        lastTag = tagInt
        buffer.append(tag.rawValue)
        buffer.append(UInt8(value.count))
        buffer.append(value)
        return self
    }

    @discardableResult
    public mutating func addByte(_ tag: TeslaSignatureTag, value: UInt8) -> Self {
        add(tag, value: Data([value]))
    }

    @discardableResult
    public mutating func addUInt32(_ tag: TeslaSignatureTag, value: UInt32) -> Self {
        var be = value.bigEndian
        let bytes = withUnsafeBytes(of: &be) { Data($0) }
        return add(tag, value: bytes)
    }

    public func serializedBytes() -> Data {
        var out = buffer
        out.append(TeslaSignatureTag.end.rawValue)
        return out
    }

    /// SHA-256(serializedTLV || trailingPayload), used as AES-GCM Additional Authenticated Data (AAD).
    public func sha256Checksum(trailingPayload: Data = Data()) -> Data {
        var hasher = SHA256()
        hasher.update(data: serializedBytes())
        if !trailingPayload.isEmpty {
            hasher.update(data: trailingPayload)
        }
        return Data(hasher.finalize())
    }

    /// HMAC-SHA256(key, serializedTLV || trailingPayload), used for SessionInfo verification.
    public func hmacSha256Checksum(key: Data, trailingPayload: Data = Data()) -> Data {
        let symKey = SymmetricKey(data: key)
        var mac = HMAC<SHA256>(key: symKey)
        mac.update(data: serializedBytes())
        if !trailingPayload.isEmpty {
            mac.update(data: trailingPayload)
        }
        return Data(mac.finalize())
    }
}
