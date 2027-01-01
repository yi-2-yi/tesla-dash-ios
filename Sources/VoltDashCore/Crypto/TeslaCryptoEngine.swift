import Foundation
import CryptoKit

public enum TeslaCryptoError: Error, Equatable, Sendable {
    case invalidPublicKeyLength(Int)
    case invalidKeyLength
    case invalidNonceLength
    case invalidTagLength
    case authenticationFailed
    case keyNotEnrolled
    case replayedResponseCounter(UInt32)
    case vehiclePublicKeyChanged
}

/// Pure Apple CryptoKit cryptographic primitives for Tesla Vehicle Command BLE Protocol.
public enum TeslaCryptoEngine {
    public static let sessionInfoLabel = "session info"

    /// Computes Tesla's BLE advertisement local name for a 17-character VIN:
    /// `"S" + hex(SHA1(VIN.uppercased())[0..<8]) + "C"`.
    public static func bleLocalName(forVIN vin: String) -> String {
        let normalized = vin.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let digest = Array(Insecure.SHA1.hash(data: Data(normalized.utf8)))
        let hexPrefix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "S\(hexPrefix)C"
    }

    /// Generates cryptographically secure random bytes.
    public static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            bytes[i] = UInt8.random(in: 0...255)
        }
        return Data(bytes)
    }

    /// Encodes a P-256 public key in Tesla's 65-byte uncompressed X9.63 format (`0x04 || X(32) || Y(32)`).
    public static func uncompressedPublicKey65(from privateKey: P256.KeyAgreement.PrivateKey) -> Data {
        privateKey.publicKey.x963Representation
    }

    /// Performs NIST P-256 ECDH with the vehicle's 65-byte uncompressed public key and derives
    /// the 128-bit session key `K = SHA1(sharedSecret32)[0..<16]` per Tesla protocol specification.
    public static func deriveSessionKey16(
        localPrivateKey: P256.KeyAgreement.PrivateKey,
        vehiclePublicKey65: Data
    ) throws -> Data {
        guard vehiclePublicKey65.count == 65, vehiclePublicKey65[vehiclePublicKey65.startIndex] == 0x04 else {
            throw TeslaCryptoError.invalidPublicKeyLength(vehiclePublicKey65.count)
        }
        let remoteKey = try P256.KeyAgreement.PublicKey(x963Representation: vehiclePublicKey65)
        let sharedSecret = try localPrivateKey.sharedSecretFromKeyAgreement(with: remoteKey)
        let secretData = sharedSecret.withUnsafeBytes { Data($0) }
        let sha1 = Array(Insecure.SHA1.hash(data: secretData))
        return Data(sha1.prefix(16))
    }

    /// Computes HMAC-SHA256 subkey `HMAC(sessionKey16, label)`.
    public static func deriveSubkey(sessionKey16: Data, label: String) -> Data {
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data(label.utf8),
            using: SymmetricKey(data: sessionKey16)
        )
        return Data(mac)
    }

    /// Computes expected SessionInfo HMAC-SHA256 authentication tag.
    public static func computeSessionInfoHmac(
        sessionKey16: Data,
        vin: String,
        challenge: Data,
        encodedSessionInfo: Data
    ) -> Data {
        let subkey = deriveSubkey(sessionKey16: sessionKey16, label: sessionInfoLabel)
        var meta = TeslaMetadataEncoder()
        meta.addByte(.signatureType, value: TeslaSignatureType.hmac.rawValue)
        meta.add(.personalization, value: Data(vin.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().utf8))
        meta.add(.challenge, value: challenge)
        return meta.hmacSha256Checksum(key: subkey, trailingPayload: encodedSessionInfo)
    }

    /// Constant-time SessionInfo HMAC verification.
    public static func verifySessionInfoHmac(
        sessionKey16: Data,
        vin: String,
        challenge: Data,
        encodedSessionInfo: Data,
        receivedTag: Data
    ) -> Bool {
        let expected = computeSessionInfoHmac(
            sessionKey16: sessionKey16,
            vin: vin,
            challenge: challenge,
            encodedSessionInfo: encodedSessionInfo
        )
        guard expected.count == receivedTag.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(expected, receivedTag) {
            diff |= (a ^ b)
        }
        return diff == 0
    }

    /// AES-128-GCM encryption returning `(ciphertext, tag16)`.
    public static func aesGcmEncrypt(
        key16: Data,
        nonce12: Data,
        plaintext: Data,
        aad: Data
    ) throws -> (ciphertext: Data, tag16: Data) {
        guard key16.count == 16 else { throw TeslaCryptoError.invalidKeyLength }
        guard nonce12.count == 12 else { throw TeslaCryptoError.invalidNonceLength }
        let nonce = try AES.GCM.Nonce(data: nonce12)
        let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key16), nonce: nonce, authenticating: aad)
        return (sealed.ciphertext, sealed.tag)
    }

    /// AES-128-GCM authenticated decryption.
    public static func aesGcmDecrypt(
        key16: Data,
        nonce12: Data,
        ciphertext: Data,
        tag16: Data,
        aad: Data
    ) throws -> Data {
        guard key16.count == 16 else { throw TeslaCryptoError.invalidKeyLength }
        guard nonce12.count == 12 else { throw TeslaCryptoError.invalidNonceLength }
        guard tag16.count == 16 else { throw TeslaCryptoError.invalidTagLength }
        let nonce = try AES.GCM.Nonce(data: nonce12)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag16)
        return try AES.GCM.open(box, using: SymmetricKey(data: key16), authenticating: aad)
    }
}
