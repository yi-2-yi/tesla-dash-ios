import Foundation
import CryptoKit

public struct SignedReadPacket: Sendable {
    public let routableMessageBytes: Data
    public let requestHash: Data
    public let uuid: Data
}

/// Authenticated cryptographic session for a single Tesla BLE domain (`VCSEC` or `INFOTAINMENT`).
/// Every outbound request is forcibly validated by `ReadOnlyFirewall` BEFORE encryption.
public final class TeslaReadOnlySession: @unchecked Sendable {
    public let domain: TeslaDomain
    public let vin: String
    public let routingAddress16: Data
    public let localPublicKey65: Data
    public let remotePublicKey65: Data
    public let sharedKey16: Data
    public let firewall: ReadOnlyFirewall

    private let lock = NSLock()
    private var epoch: Data
    private var counter: UInt32
    private var lastSyncedClock: UInt32
    private var timeZeroSeconds: TimeInterval
    private var seenResponseCounters: [Data: Set<UInt32>] = [:]

    public init(
        domain: TeslaDomain,
        vin: String,
        routingAddress16: Data,
        localPublicKey65: Data,
        remotePublicKey65: Data,
        sharedKey16: Data,
        epoch: Data,
        counter: UInt32,
        clockTime: UInt32,
        firewall: ReadOnlyFirewall,
        now: Date = .now
    ) {
        self.domain = domain
        self.vin = vin.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.routingAddress16 = routingAddress16
        self.localPublicKey65 = localPublicKey65
        self.remotePublicKey65 = remotePublicKey65
        self.sharedKey16 = sharedKey16
        self.epoch = epoch
        self.counter = counter
        self.lastSyncedClock = clockTime
        self.timeZeroSeconds = now.timeIntervalSince1970 - TimeInterval(clockTime)
        self.firewall = firewall
    }

    public static func fromAuthenticatedHandshake(
        domain: TeslaDomain,
        vin: String,
        routingAddress16: Data,
        localPrivateKey: P256.KeyAgreement.PrivateKey,
        challenge: Data,
        encodedSessionInfo: Data,
        hmacTag: Data,
        firewall: ReadOnlyFirewall,
        now: Date = .now
    ) throws -> TeslaReadOnlySession {
        let info = try TeslaReadOnlyDecoder.decodeSessionInfo(encodedSessionInfo)
        if info.status == 1 {
            throw TeslaCryptoError.keyNotEnrolled
        }
        let sessionKey16 = try TeslaCryptoEngine.deriveSessionKey16(
            localPrivateKey: localPrivateKey,
            vehiclePublicKey65: info.publicKey
        )
        guard TeslaCryptoEngine.verifySessionInfoHmac(
            sessionKey16: sessionKey16,
            vin: vin,
            challenge: challenge,
            encodedSessionInfo: encodedSessionInfo,
            receivedTag: hmacTag
        ) else {
            throw TeslaCryptoError.authenticationFailed
        }

        return TeslaReadOnlySession(
            domain: domain,
            vin: vin,
            routingAddress16: routingAddress16,
            localPublicKey65: TeslaCryptoEngine.uncompressedPublicKey65(from: localPrivateKey),
            remotePublicKey65: info.publicKey,
            sharedKey16: sessionKey16,
            epoch: info.epoch,
            counter: info.counter,
            clockTime: info.clockTime,
            firewall: firewall,
            now: now
        )
    }

    public func updateFromVerifiedSessionInfo(_ info: DecodedSessionInfo, now: Date = .now) throws {
        try lock.withLock {
            if !info.publicKey.isEmpty && info.publicKey != remotePublicKey65 {
                throw TeslaCryptoError.vehiclePublicKeyChanged
            }
            let epochChanged = info.epoch != epoch
            if epochChanged || info.clockTime >= lastSyncedClock {
                if epochChanged {
                    counter = info.counter
                    epoch = info.epoch
                } else if info.counter > counter {
                    counter = info.counter
                }
                lastSyncedClock = info.clockTime
                timeZeroSeconds = now.timeIntervalSince1970 - TimeInterval(info.clockTime)
            }
        }
    }

    /// Encrypts a strictly validated read-only request (`GetVehicleData` or `VCSEC.InformationRequest`).
    /// Uses `flags = 0x12` (`FLAG_ENCRYPT_RESPONSE | FLAG_SUPPORTS_COMPRESSION_ZLIB`) for Infotainment reads
    /// so Tesla 2026.44+ firmware compresses large `DriveState` payloads automatically.
    public func encryptReadOnlyRequest(
        payloadKind: TeslaOutboundPayloadKind,
        expiresInSeconds: UInt32 = 10,
        now: Date = .now,
        nonceOverride: Data? = nil
    ) throws -> SignedReadPacket {
        // LAYER 3 ENFORCEMENT: Every single packet passes through the Read-Only Firewall BEFORE encryption.
        try firewall.validateTeslaOutbound(domain: domain, payloadKind: payloadKind)

        let plaintext: Data
        let flagsMask: UInt32
        switch payloadKind {
        case .carServerAction(let data):
            plaintext = data
            flagsMask = TeslaMessageFlags.readTelemetryFlags // 0x12 (Encrypt + Zlib support)
        case .vcsecUnsignedMessage(let data):
            plaintext = data
            flagsMask = TeslaMessageFlags.encryptResponse    // 0x02
        case .sessionInfoRequest:
            throw ReadOnlyViolationError.disallowedTeslaPayload("SessionInfoRequest must not be AES-GCM encrypted")
        }

        let (nextCounter, currentEpoch, expiresAt): (UInt32, Data, UInt32) = lock.withLock {
            counter = counter &+ 1
            let vehicleClock = max(0, Int64(now.timeIntervalSince1970 - timeZeroSeconds))
            let exp = UInt32(truncatingIfNeeded: max(1, vehicleClock + Int64(expiresInSeconds)))
            return (counter, epoch, exp)
        }

        var meta = TeslaMetadataEncoder()
        meta.addByte(.signatureType, value: TeslaSignatureType.aesGcmPersonalized.rawValue)
        meta.addByte(.domain, value: UInt8(domain.rawValue))
        meta.add(.personalization, value: Data(vin.utf8))
        meta.add(.epoch, value: currentEpoch)
        meta.addUInt32(.expiresAt, value: expiresAt)
        meta.addUInt32(.counter, value: nextCounter)
        if flagsMask != 0 {
            meta.addUInt32(.flags, value: flagsMask)
        }

        let aad = meta.sha256Checksum()
        let nonce = nonceOverride ?? TeslaCryptoEngine.randomBytes(count: 12)
        let (ciphertext, tag16) = try TeslaCryptoEngine.aesGcmEncrypt(
            key16: sharedKey16,
            nonce12: nonce,
            plaintext: plaintext,
            aad: aad
        )

        let uuid16 = TeslaCryptoEngine.randomBytes(count: 16)
        let wire = TeslaReadOnlyEncoder.encodeSignedRoutableMessage(
            domain: domain,
            routingAddress16: routingAddress16,
            ciphertext: ciphertext,
            clientPublicKey65: localPublicKey65,
            epoch: currentEpoch,
            nonce12: nonce,
            counter: nextCounter,
            expiresAt: expiresAt,
            tag16: tag16,
            uuid16: uuid16,
            flags: flagsMask
        )

        var requestHash = Data(capacity: 17)
        requestHash.append(TeslaSignatureType.aesGcmPersonalized.rawValue)
        requestHash.append(tag16)

        return SignedReadPacket(routableMessageBytes: wire, requestHash: requestHash, uuid: uuid16)
    }

    /// Decrypts an authenticated AES-GCM-Response payload and transparently inflates RFC 1950 zlib
    /// when `FLAG_COMPRESSED_ZLIB (0x08)` is set in the vehicle response flags.
    public func decryptAndInflateResponse(
        _ response: DecodedRoutableMessage,
        requestHash: Data
    ) throws -> Data {
        var payload: Data

        if response.hasEncryptedResponse,
           let nonce = response.aesGcmResponseNonce,
           let tag16 = response.aesGcmResponseTag,
           let ciphertext = response.protobufPayload {
            try lock.withLock {
                var seen = seenResponseCounters[requestHash] ?? []
                if seen.contains(response.aesGcmResponseCounter) {
                    throw TeslaCryptoError.replayedResponseCounter(response.aesGcmResponseCounter)
                }
                seen.insert(response.aesGcmResponseCounter)
                seenResponseCounters[requestHash] = seen
                if seenResponseCounters.count > 64 {
                    seenResponseCounters.removeAll(keepingCapacity: true)
                }
            }

            var meta = TeslaMetadataEncoder()
            meta.addByte(.signatureType, value: TeslaSignatureType.aesGcmResponse.rawValue)
            meta.addByte(.domain, value: UInt8(response.fromDomain.rawValue))
            meta.add(.personalization, value: Data(vin.utf8))
            meta.addUInt32(.counter, value: response.aesGcmResponseCounter)
            meta.addUInt32(.flags, value: response.flags)
            meta.add(.requestHash, value: requestHash)
            meta.addUInt32(.fault, value: response.signedMessageFault.rawValue)

            let aad = meta.sha256Checksum()
            payload = try TeslaCryptoEngine.aesGcmDecrypt(
                key16: sharedKey16,
                nonce12: nonce,
                ciphertext: ciphertext,
                tag16: tag16,
                aad: aad
            )
        } else {
            payload = response.protobufPayload ?? Data()
        }

        // Inflate ONLY AFTER AES-GCM authentication succeeds.
        if response.isZlibCompressed, !payload.isEmpty {
            payload = try ZlibDecompressor.inflateRFC1950(payload)
        }

        return payload
    }
}
