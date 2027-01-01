import XCTest
@testable import VoltDashCore

final class ReadOnlyFirewallTests: XCTestCase {

    // MARK: - Tesla BLE Allowlist Verification

    func testAllowsGetVehicleDataCategories() throws {
        let fw = ReadOnlyFirewall()
        for category in VehicleDataCategory.allCases {
            let wire = TeslaReadOnlyEncoder.encodeGetVehicleData(category)
            XCTAssertNoThrow(try fw.validateTeslaOutbound(domain: .infotainment, payloadKind: .carServerAction(wire)))
        }
        XCTAssertEqual(fw.allowedReadCount, VehicleDataCategory.allCases.count)
        XCTAssertEqual(fw.blockedWriteCount, 0)
    }

    func testAllowsVCSECStatusAndReadOnlyKeyPairing() throws {
        let fw = ReadOnlyFirewall()
        let statusReq = TeslaReadOnlyEncoder.encodeVCSECGetStatus()
        XCTAssertNoThrow(try fw.validateTeslaOutbound(domain: .vehicleSecurity, payloadKind: .vcsecUnsignedMessage(statusReq)))

        let fakePubKey = Data([0x04] + Array(repeating: UInt8(0xAA), count: 64))
        let pairReq = TeslaReadOnlyEncoder.encodeReadOnlyKeyPairingRequest(publicKeyUncompressed65: fakePubKey)
        XCTAssertNoThrow(try fw.validateTeslaOutbound(domain: .vehicleSecurity, payloadKind: .vcsecUnsignedMessage(pairReq)))
        XCTAssertEqual(fw.blockedWriteCount, 0)
    }

    // MARK: - Tesla BLE Mutating Write Blocking Proofs

    func testBlocksVCSECRKELockUnlockAction() {
        let fw = ReadOnlyFirewall()
        // Construct forbidden VCSEC.UnsignedMessage { RKEAction(2): RKE_ACTION_UNLOCK(0) }
        var forbidden = ProtobufWriter()
        forbidden.writeUInt32(tag: 2, value: 0)

        XCTAssertThrowsError(try fw.validateTeslaOutbound(domain: .vehicleSecurity, payloadKind: .vcsecUnsignedMessage(forbidden.data))) { error in
            guard case ReadOnlyViolationError.disallowedTeslaPayload = error else {
                XCTFail("Expected disallowedTeslaPayload, got \(error)")
                return
            }
        }
        XCTAssertEqual(fw.blockedWriteCount, 1)
    }

    func testBlocksVCSECClosureMoveTrunkOrDoorRequest() {
        let fw = ReadOnlyFirewall()
        // Construct forbidden VCSEC.UnsignedMessage { closureMoveRequest(4): { frontTrunk(6): OPEN(3) } }
        var forbidden = ProtobufWriter()
        forbidden.writeMessage(tag: 4) { closure in
            closure.writeUInt32(tag: 6, value: 3)
        }

        XCTAssertThrowsError(try fw.validateTeslaOutbound(domain: .vehicleSecurity, payloadKind: .vcsecUnsignedMessage(forbidden.data)))
        XCTAssertEqual(fw.blockedWriteCount, 1)
    }

    func testBlocksPairingWithOwnerOrDriverRole() {
        let fw = ReadOnlyFirewall()
        let fakePubKey = Data([0x04] + Array(repeating: UInt8(0xBB), count: 64))

        // Attempt to pair with ROLE_OWNER (2) instead of ROLE_VEHICLE_MONITOR (5)
        var unsigned = ProtobufWriter()
        unsigned.writeMessage(tag: 16) { wl in
            wl.writeMessage(tag: 5) { perm in
                perm.writeMessage(tag: 1) { pk in pk.writeBytes(tag: 1, value: fakePubKey) }
                perm.writeUInt32(tag: 4, value: 2) // ROLE_OWNER — MUST BE BLOCKED
            }
        }

        XCTAssertThrowsError(try fw.validateTeslaOutbound(domain: .vehicleSecurity, payloadKind: .vcsecUnsignedMessage(unsigned.data))) { error in
            XCTAssertEqual(error as? ReadOnlyViolationError, .nonReadOnlyKeyRole(2))
        }
        XCTAssertEqual(fw.blockedWriteCount, 1)
    }

    func testBlocksMutatingCarServerCommands() {
        let fw = ReadOnlyFirewall()
        // Forbidden CarServer commands: chargingSetLimit(5), hvacAuto(10), mediaVolume(16), flashLights(26), setVehicleName(54)
        let mutatingTags: [UInt32] = [5, 6, 10, 14, 15, 16, 26, 27, 30, 34, 54]

        for tag in mutatingTags {
            var action = ProtobufWriter()
            action.writeMessage(tag: 2) { va in
                va.writeEmptyMessage(tag: tag)
            }
            XCTAssertThrowsError(
                try fw.validateTeslaOutbound(domain: .infotainment, payloadKind: .carServerAction(action.data)),
                "Must block mutating VehicleAction tag \(tag)"
            )
        }
        XCTAssertEqual(fw.blockedWriteCount, mutatingTags.count)
    }

    func testBlocksPiggybackedMutatingCommandAlongsideGetVehicleData() {
        let fw = ReadOnlyFirewall()
        var sneaky = ProtobufWriter()
        sneaky.writeMessage(tag: 2) { va in
            va.writeMessage(tag: 1) { gvd in gvd.writeEmptyMessage(tag: 4) } // valid GetDriveState
            va.writeEmptyMessage(tag: 16) // piggybacked MediaUpdateVolume
        }
        XCTAssertThrowsError(try fw.validateTeslaOutbound(domain: .infotainment, payloadKind: .carServerAction(sneaky.data)))
    }

    // MARK: - Passive Listen-Only CAN / OBD-II Blocking Proofs

    func testAllowsSilentCanInitAndHardwareFilters() throws {
        let fw = ReadOnlyFirewall()
        for cmd in Elm327SilentParser.standardSilentInitCommands + Elm327SilentParser.stnPassFilterCommands {
            let wire = try fw.validateCanAdapterCommand(cmd)
            XCTAssertTrue(wire.last == UInt8(ascii: "\r"))
        }
        XCTAssertEqual(fw.blockedWriteCount, 0)
    }

    func testBlocksCanTransmitActiveModeAndDiagnosticWrites() {
        let fw = ReadOnlyFirewall()
        let forbiddenCommands = [
            "AT CSM1",          // Disables silent mode!
            "AT SH 7DF",        // Sets CAN transmit header!
            "010D",             // Active OBD PID query
            "3F5 01 00 00 00",  // Raw CAN bus frame injection
            "2E F1 90 AA BB",   // UDS WriteDataByIdentifier
            "31 01 FF 00"       // UDS RoutineControl
        ]

        for cmd in forbiddenCommands {
            XCTAssertThrowsError(try fw.validateCanAdapterCommand(cmd), "Must block CAN write/active cmd: \(cmd)")
        }
        XCTAssertEqual(fw.blockedWriteCount, forbiddenCommands.count)
    }
}
