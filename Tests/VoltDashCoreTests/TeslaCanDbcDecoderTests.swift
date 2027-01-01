import XCTest
@testable import VoltDashCore

final class TeslaCanDbcDecoderTests: XCTestCase {

    func testDecodeTurnSignalsAndHeadlightsFrom0x3F5() throws {
        // bit 0..1 = Left indicator = 2 (ACTIVE_HIGH)
        // bit 2..3 = Right indicator = 0 (OFF)
        // bit 4..7 = Hazard = 0
        // bit 28..29 = LowBeamLeft = 1 (byte 3 bit 4 -> 0x10)
        // bit 32..33 = HighBeamLeft = 1 (byte 4 bit 0 -> 0x01)
        let bytes: [UInt8] = [0x02, 0x00, 0x00, 0x10, 0x01, 0x00, 0x00, 0x00]
        let patch = try XCTUnwrap(TeslaCanDbcDecoder.decode(CanFrame(id: 0x3F5, data: bytes)))

        XCTAssertEqual(patch.leftTurnActive, true)
        XCTAssertEqual(patch.rightTurnActive, false)
        XCTAssertEqual(patch.hazardActive, false)
        XCTAssertEqual(patch.lowBeamOn, true)
        XCTAssertEqual(patch.highBeamOn, true)
    }

    func testDecodeHazardActivatesBothTurnIndicators() throws {
        // bit 4..7 = Hazard = 1 (HAZARD_REQUEST_BUTTON -> byte 0 = 0x10)
        let bytes: [UInt8] = [0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        let patch = try XCTUnwrap(TeslaCanDbcDecoder.decode(CanFrame(id: 0x3F5, data: bytes)))

        XCTAssertEqual(patch.hazardActive, true)
        XCTAssertEqual(patch.leftTurnActive, true)
        XCTAssertEqual(patch.rightTurnActive, true)
    }

    func testDecodeSpeedFrom0x257() throws {
        // Target speed = 100.0 kph -> raw = (100 + 40) / 0.08 = 1750 (0x6D6) at bit 12|12
        let rawVal: UInt64 = 1750 << 12
        let bytes = withUnsafeBytes(of: rawVal.littleEndian) { Array($0) }
        let patch = try XCTUnwrap(TeslaCanDbcDecoder.decode(CanFrame(id: 0x257, data: bytes)))

        XCTAssertEqual(patch.speedKph ?? -1, 100.0, accuracy: 0.1)
    }

    func testDecodeGearBrakeAndAccelFrom0x118() throws {
        // DI_brakePedalState (19|2) = 1, DI_gear (21|3) = 4 (D), DI_accelPedalPos (32|8) = 125 (50.0%)
        let rawVal: UInt64 = (1 << 19) | (4 << 21) | (125 << 32)
        let bytes = withUnsafeBytes(of: rawVal.littleEndian) { Array($0) }
        let patch = try XCTUnwrap(TeslaCanDbcDecoder.decode(CanFrame(id: 0x118, data: bytes)))

        XCTAssertEqual(patch.gear, .drive)
        XCTAssertEqual(patch.brakePedalPressed, true)
        XCTAssertEqual(patch.accelPedalPercent ?? -1, 50.0, accuracy: 0.1)
    }

    func testDecodeHvPowerDischargeAndRegenFrom0x132() throws {
        // 400.00 V (raw 40000), -100.0 A signed raw = +1000 => SmoothBattCurrent = 1000 * -0.1 = -100 A => -40 kW Regen
        let vRaw: UInt16 = 40000
        let iRawSigned: Int16 = 1000 // yields -100 A (regen)
        var bytes: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0]
        bytes[0] = UInt8(vRaw & 0xFF)
        bytes[1] = UInt8((vRaw >> 8) & 0xFF)
        let iBits = UInt16(bitPattern: iRawSigned)
        bytes[2] = UInt8(iBits & 0xFF)
        bytes[3] = UInt8((iBits >> 8) & 0xFF)

        let patch = try XCTUnwrap(TeslaCanDbcDecoder.decode(CanFrame(id: 0x132, data: bytes)))
        XCTAssertEqual(patch.packVoltage ?? 0, 400.0, accuracy: 0.05)
        XCTAssertEqual(patch.powerKw ?? 0, -40.0, accuracy: 0.1)
    }

    func testDecodeAutopilotBlindSpotAndSpeedLimitFrom0x399() throws {
        // DAS_autopilotState (0|4) = 5 (ACTIVE_NAV)
        // DAS_blindSpotRearLeft (4|2) = 1 (caution)
        // DAS_blindSpotRearRight (6|2) = 2 (critical)
        // DAS_fusedSpeedLimit (8|5) = 24 => 24 * 5 = 120 kph
        let rawVal: UInt64 = 5 | (1 << 4) | (2 << 6) | (24 << 8)
        let bytes = withUnsafeBytes(of: rawVal.littleEndian) { Array($0) }
        let patch = try XCTUnwrap(TeslaCanDbcDecoder.decode(CanFrame(id: 0x399, data: bytes)))

        XCTAssertEqual(patch.autopilotState, .activeNav)
        XCTAssertEqual(patch.blindSpotLeft, .caution)
        XCTAssertEqual(patch.blindSpotRight, .critical)
        XCTAssertEqual(patch.speedLimitKph, 120)
    }

    func testElm327ParserHandlesSplitChunksAndFusionPriority() {
        let parser = Elm327SilentParser()
        let f1 = parser.ingest(chunk: Data("3F50200".utf8))
        XCTAssertTrue(f1.isEmpty)
        let f2 = parser.ingest(chunk: Data("001000000000\r".utf8))
        XCTAssertEqual(f2.count, 1)
        XCTAssertEqual(f2[0].id, 0x3F5)

        // Verify CAN takes priority over BLE for real-time speed while BLE supplies navigation
        let fusion = TelemetryFusionEngine()
        let now = Date()
        var canPatch = DecodedCanPatch()
        canPatch.speedKph = 118.5
        canPatch.leftTurnActive = true
        fusion.ingestCanPatch(canPatch, now: now)

        var blePatch = DecodedVehicleDataPatch()
        blePatch.speedKph = 112.0 // slightly lagging BLE speed should NOT override fresh CAN speed
        blePatch.navigation = NavigationTelemetry(isActive: true, destinationName: "Home", minutesToArrival: 12, kmToArrival: 15)
        let snap = fusion.ingestBleVehicleData(blePatch, now: now.addingTimeInterval(0.2))

        XCTAssertEqual(snap.speedKph, 118.5)
        XCTAssertTrue(snap.turnSignals.leftActive)
        XCTAssertEqual(snap.navigation.destinationName, "Home")
    }
}
