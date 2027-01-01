import XCTest
import CryptoKit
#if canImport(zlib)
import zlib
#endif
@testable import VoltDashCore

final class TeslaProtocolCryptoTests: XCTestCase {

    func testVinToBleLocalNameFormat() {
        let name = TeslaCryptoEngine.bleLocalName(forVIN: "5yj3e1ea7pf000001")
        XCTAssertEqual(name.count, 18) // "S" + 16 hex chars + "C"
        XCTAssertTrue(name.hasPrefix("S"))
        XCTAssertTrue(name.hasSuffix("C"))
        // Case-insensitive VIN produces identical local name
        XCTAssertEqual(name, TeslaCryptoEngine.bleLocalName(forVIN: "5YJ3E1EA7PF000001"))
    }

    func testSessionInfoRequestUsesUuidAsChallenge() throws {
        let pub = Data([0x04] + Array(repeating: UInt8(0x33), count: 64))
        let challenge = Data(repeating: 0x5A, count: 16)
        let routing = Data(repeating: 0x12, count: 16)
        let wire = TeslaReadOnlyEncoder.encodeSessionInfoRequest(
            domain: .infotainment,
            clientPublicKey65: pub,
            challenge16: challenge,
            routingAddress16: routing
        )
        let decoded = try TeslaReadOnlyDecoder.decodeRoutableMessage(wire)
        XCTAssertEqual(decoded.uuid, challenge)
    }

    func testBleTwoByteFramingRoundtripWithFragmentation() {
        let payload1 = Data([0x10, 0x20, 0x30, 0x40, 0x50, 0x60])
        let payload2 = Data(repeating: 0xAB, count: 45)

        let chunks1 = TeslaBleFrameDecoder.encodeFramed(payload1, maxChunkSize: 4)
        let chunks2 = TeslaBleFrameDecoder.encodeFramed(payload2, maxChunkSize: 20)

        let decoder = TeslaBleFrameDecoder()
        var decoded: [Data] = []
        for c in chunks1 + chunks2 {
            decoded.append(contentsOf: decoder.append(chunk: c))
        }
        XCTAssertEqual(decoded, [payload1, payload2])
    }

    func testBleStalePartialFrameDiscardedAfterOneSecond() {
        let decoder = TeslaBleFrameDecoder()
        let t0 = Date(timeIntervalSince1970: 1000)
        // Send incomplete 20-byte frame header + 3 bytes
        _ = decoder.append(chunk: Data([0x00, 0x14, 0xAA, 0xBB, 0xCC]), now: t0)

        // 1.5 seconds later, a fresh valid 3-byte frame arrives
        let fresh = TeslaBleFrameDecoder.encodeFramed(Data([0x01, 0x02, 0x03]), maxChunkSize: 20)[0]
        let out = decoder.append(chunk: fresh, now: t0.addingTimeInterval(1.5))
        XCTAssertEqual(out, [Data([0x01, 0x02, 0x03])])
    }

    func testAuthenticatedHandshakeAndEncryptedCompressedDriveStateRoundtrip() throws {
        let vin = "LRWYGCFS0PC000001"
        let firewall = ReadOnlyFirewall()
        let clientPriv = P256.KeyAgreement.PrivateKey()
        let vehiclePriv = P256.KeyAgreement.PrivateKey()
        let challenge = Data(repeating: 0x42, count: 16)
        let epoch = Data(repeating: 0x11, count: 16)
        let routingAddr = Data(repeating: 0x22, count: 16)

        // Vehicle creates SessionInfo
        var sessionInfoWriter = ProtobufWriter()
        sessionInfoWriter.writeUInt32(tag: 1, value: 10)
        sessionInfoWriter.writeBytes(tag: 2, value: TeslaCryptoEngine.uncompressedPublicKey65(from: vehiclePriv))
        sessionInfoWriter.writeBytes(tag: 3, value: epoch)
        sessionInfoWriter.writeFixed32(tag: 4, value: 5000)
        sessionInfoWriter.writeUInt32(tag: 5, value: 0) // SESSION_INFO_STATUS_OK
        let encodedSessionInfo = sessionInfoWriter.data

        let sharedKey16 = try TeslaCryptoEngine.deriveSessionKey16(
            localPrivateKey: vehiclePriv,
            vehiclePublicKey65: TeslaCryptoEngine.uncompressedPublicKey65(from: clientPriv)
        )
        let hmacTag = TeslaCryptoEngine.computeSessionInfoHmac(
            sessionKey16: sharedKey16,
            vin: vin,
            challenge: challenge,
            encodedSessionInfo: encodedSessionInfo
        )

        // Client verifies handshake & builds session
        let session = try TeslaReadOnlySession.fromAuthenticatedHandshake(
            domain: .infotainment,
            vin: vin,
            routingAddress16: routingAddr,
            localPrivateKey: clientPriv,
            challenge: challenge,
            encodedSessionInfo: encodedSessionInfo,
            hmacTag: hmacTag,
            firewall: firewall
        )

        // Client encrypts a strictly read-only GetVehicleData{getDriveState} request
        let getDriveWire = TeslaReadOnlyEncoder.encodeGetVehicleData(.driveState)
        let signedReq = try session.encryptReadOnlyRequest(payloadKind: .carServerAction(getDriveWire))
        let decodedOut = try TeslaReadOnlyDecoder.decodeRoutableMessage(signedReq.routableMessageBytes)
        XCTAssertEqual(decodedOut.flags, TeslaMessageFlags.readTelemetryFlags) // 0x12 (Encrypt + Zlib)

        // Construct simulated VehicleData{DriveState(speed=65mph, gear=D, power=42kW, dest="Airport")}
        var drivePayload = ProtobufWriter()
        drivePayload.writeMessage(tag: 2) { vd in // CarServer.Response.vehicleData(2)
            vd.writeMessage(tag: 5) { ds in // DriveState(5)
                ds.writeMessage(tag: 1) { ss in ss.writeEmptyMessage(tag: 5) } // ShiftState.D(5)
                ds.writeUInt32(tag: 103, value: 42) // power = 42 kW
                ds.writeFixed32(tag: 106, value: Float(65.0).bitPattern) // speed_float = 65 mph
                ds.writeBytes(tag: 7, value: Data("Airport".utf8))
                ds.writeFixed32(tag: 8, value: Float(18.0).bitPattern) // ETA 18 min
                ds.writeFixed32(tag: 11, value: Float(64.0).bitPattern) // Arrival SoC 64%
            }
        }

        // Compress with RFC 1950 zlib (simulating Tesla 2026.44+ firmware FLAG_COMPRESSED_ZLIB = 0x08)
        let compressedPayload = try compressRFC1950(drivePayload.data)
        let responseNonce = Data(repeating: 0x77, count: 12)
        let responseFlags = TeslaMessageFlags.compressedZlib // 0x08
        let responseCounter: UInt32 = 1

        var respMeta = TeslaMetadataEncoder()
        respMeta.addByte(.signatureType, value: TeslaSignatureType.aesGcmResponse.rawValue)
        respMeta.addByte(.domain, value: UInt8(TeslaDomain.infotainment.rawValue))
        respMeta.add(.personalization, value: Data(vin.utf8))
        respMeta.addUInt32(.counter, value: responseCounter)
        respMeta.addUInt32(.flags, value: responseFlags)
        respMeta.add(.requestHash, value: signedReq.requestHash)
        respMeta.addUInt32(.fault, value: 0)

        let (respCipher, respTag) = try TeslaCryptoEngine.aesGcmEncrypt(
            key16: sharedKey16,
            nonce12: responseNonce,
            plaintext: compressedPayload,
            aad: respMeta.sha256Checksum()
        )

        var simulatedResponse = DecodedRoutableMessage()
        simulatedResponse.fromDomain = .infotainment
        simulatedResponse.protobufPayload = respCipher
        simulatedResponse.aesGcmResponseNonce = responseNonce
        simulatedResponse.aesGcmResponseCounter = responseCounter
        simulatedResponse.aesGcmResponseTag = respTag
        simulatedResponse.flags = responseFlags

        // Decrypt + inflate + decode DriveState
        let inflated = try session.decryptAndInflateResponse(simulatedResponse, requestHash: signedReq.requestHash)
        let patch = try TeslaReadOnlyDecoder.decodeCarServerResponse(inflated)

        XCTAssertEqual(patch.gear, .drive)
        XCTAssertEqual(patch.powerKw, 42)
        XCTAssertEqual(patch.speedKph ?? 0, 65.0 * 1.609344, accuracy: 0.1)
        XCTAssertEqual(patch.navigation?.destinationName, "Airport")
        XCTAssertEqual(patch.navigation?.arrivalEnergyPercent, 64.0)

        // Anti-replay: replaying the same response counter MUST fail
        XCTAssertThrowsError(try session.decryptAndInflateResponse(simulatedResponse, requestHash: signedReq.requestHash))
    }

    func testLocationStatePrefersChinaGCJ02CorrectedCoordinates() throws {
        var vd = ProtobufWriter()
        vd.writeMessage(tag: 8) { loc in
            loc.writeFixed32(tag: 101, value: Float(31.2304).bitPattern)
            loc.writeFixed32(tag: 102, value: Float(121.4737).bitPattern)
            loc.writeFixed32(tag: 109, value: Float(31.2285).bitPattern) // corrected_latitude
            loc.writeFixed32(tag: 110, value: Float(121.4782).bitPattern) // corrected_longitude
            loc.writeUInt32(tag: 103, value: 185)
        }
        let patch = try TeslaReadOnlyDecoder.decodeVehicleData(vd.data)
        XCTAssertEqual(patch.location?.isValid, true)
        XCTAssertEqual(patch.location?.isGCJ02Corrected, true)
        XCTAssertEqual(patch.location?.latitude ?? 0, 31.2285, accuracy: 0.001)
        XCTAssertEqual(patch.location?.longitude ?? 0, 121.4782, accuracy: 0.001)
        XCTAssertEqual(patch.location?.headingDeg, 185)
    }

    func testCutDownLocationStateWithoutCoordinatesNeverOverwritesValidGPS() throws {
        // Tesla 2026+ firmware piggybacks a cut-down LocationState with ONLY location_name (tag 113)
        var vd = ProtobufWriter()
        vd.writeMessage(tag: 8) { loc in
            loc.writeBytes(tag: 113, value: Data("Paris".utf8))
        }
        let patch = try TeslaReadOnlyDecoder.decodeVehicleData(vd.data)
        XCTAssertNil(patch.location)
        XCTAssertEqual(patch.locationLabel, "Paris")

        let fusion = TelemetryFusionEngine()
        let t0 = Date(timeIntervalSince1970: 2000)
        _ = fusion.ingestPhoneLocation(latitude: 48.8566, longitude: 2.3522, headingDeg: 120, now: t0)
        let after = fusion.ingestBleVehicleData(patch, now: t0.addingTimeInterval(0.3))

        XCTAssertTrue(after.location.isValid)
        XCTAssertEqual(after.location.latitude, 48.8566, accuracy: 0.0001)
        XCTAssertEqual(after.location.longitude, 2.3522, accuracy: 0.0001)
        XCTAssertEqual(after.location.locationLabel, "Paris")
    }

    func testLocationStateDecodesNativeLatLongAndGeoHeading() throws {
        var vd = ProtobufWriter()
        vd.writeMessage(tag: 8) { loc in
            loc.writeFixed32(tag: 106, value: Float(48.8566).bitPattern) // native_latitude
            loc.writeFixed32(tag: 107, value: Float(2.3522).bitPattern)  // native_longitude
            loc.writeFixed32(tag: 116, value: Float(270.0).bitPattern)   // geo_heading
        }
        let patch = try TeslaReadOnlyDecoder.decodeVehicleData(vd.data)
        XCTAssertEqual(patch.location?.isValid, true)
        XCTAssertEqual(patch.location?.isGCJ02Corrected, false)
        XCTAssertEqual(patch.location?.latitude ?? 0, 48.8566, accuracy: 0.001)
        XCTAssertEqual(patch.location?.longitude ?? 0, 2.3522, accuracy: 0.001)
        XCTAssertEqual(patch.location?.headingDeg ?? 0, 270.0, accuracy: 0.1)
    }

    func testDriveStateCoordinateOnlyRouteAndCanceledRouteClearing() throws {
        // 1. Coordinate-only active route (tag 12 LatLong without destination string)
        var vdActive = ProtobufWriter()
        vdActive.writeMessage(tag: 5) { ds in
            ds.writeMessage(tag: 12) { ll in
                ll.writeFixed32(tag: 1, value: Float(48.8738).bitPattern)
                ll.writeFixed32(tag: 2, value: Float(2.2950).bitPattern)
            }
        }
        let activePatch = try TeslaReadOnlyDecoder.decodeVehicleData(vdActive.data)
        XCTAssertTrue(activePatch.didDecodeDriveState)
        XCTAssertEqual(activePatch.navigation?.isActive, true)
        XCTAssertEqual(activePatch.navigation?.destinationName, "车机导航目的地")
        XCTAssertEqual(activePatch.navigation?.destinationLatitude ?? 0, 48.8738, accuracy: 0.001)
        XCTAssertEqual(activePatch.navigation?.destinationLongitude ?? 0, 2.2950, accuracy: 0.001)

        let fusion = TelemetryFusionEngine()
        let t0 = Date(timeIntervalSince1970: 3000)
        let s1 = fusion.ingestBleVehicleData(activePatch, now: t0)
        XCTAssertTrue(s1.navigation.isActive)

        // 2. Subsequent DriveState without route fields must clear canceled navigation
        var vdCleared = ProtobufWriter()
        vdCleared.writeMessage(tag: 5) { ds in
            ds.writeMessage(tag: 1) { ss in ss.writeEmptyMessage(tag: 5) } // ShiftState.D
            ds.writeFixed32(tag: 106, value: Float(30.0).bitPattern)
        }
        let clearedPatch = try TeslaReadOnlyDecoder.decodeVehicleData(vdCleared.data)
        XCTAssertTrue(clearedPatch.didDecodeDriveState)
        XCTAssertNil(clearedPatch.navigation)

        let s2 = fusion.ingestBleVehicleData(clearedPatch, now: t0.addingTimeInterval(0.5))
        XCTAssertFalse(s2.navigation.isActive)
    }

    func testResetForLiveVehicleAndChinaGCJ02FusionStability() {
        let fusion = TelemetryFusionEngine()
        var sim = TelemetrySnapshot()
        sim.location = LocationTelemetry(latitude: 37.3346, longitude: -122.0090, headingDeg: 320, isValid: true)
        sim.navigation = NavigationTelemetry(isActive: true, destinationName: "SF Supercharger", destinationLatitude: 37.77, destinationLongitude: -122.41)
        _ = fusion.replaceWithSimulatorSnapshot(sim)

        // Switching to real vehicle wipes simulator Cupertino coords & route
        let reset = fusion.resetForLiveVehicle(bleConnected: true, canConnected: false)
        XCTAssertFalse(reset.location.isValid)
        XCTAssertEqual(reset.location.latitude, 0)
        XCTAssertFalse(reset.navigation.isActive)

        // China GCJ-02 BLE fix stays protected against raw WGS-84 phone GPS oscillation
        let t0 = Date(timeIntervalSince1970: 4000)
        var chinaPatch = DecodedVehicleDataPatch()
        chinaPatch.location = LocationTelemetry(
            latitude: 31.2285,
            longitude: 121.4782,
            headingDeg: 90,
            isGCJ02Corrected: true,
            isValid: true,
            updatedAt: t0
        )
        _ = fusion.ingestBleVehicleData(chinaPatch, now: t0)
        let afterPhone = fusion.ingestPhoneLocation(latitude: 31.2304, longitude: 121.4737, headingDeg: 95, now: t0.addingTimeInterval(1.0))
        XCTAssertTrue(afterPhone.location.isGCJ02Corrected)
        XCTAssertEqual(afterPhone.location.latitude, 31.2285, accuracy: 0.0001)
        XCTAssertEqual(afterPhone.location.longitude, 121.4782, accuracy: 0.0001)
        XCTAssertEqual(afterPhone.location.headingDeg, 95, accuracy: 0.1)
    }

    private func compressRFC1950(_ input: Data) throws -> Data {
        #if canImport(zlib)
        var destLen = compressBound(uLong(input.count))
        var dest = [UInt8](repeating: 0, count: Int(destLen))
        let res = input.withUnsafeBytes { srcPtr -> Int32 in
            let src = srcPtr.bindMemory(to: Bytef.self).baseAddress!
            return zlib.compress(&dest, &destLen, src, uLong(input.count))
        }
        XCTAssertEqual(res, Z_OK)
        return Data(dest.prefix(Int(destLen)))
        #else
        return input
        #endif
    }
}
