import Foundation

/// A single raw standard 11-bit CAN bus frame received passively in listen-only mode.
public struct CanFrame: Equatable, Sendable {
    public let id: UInt16
    public let data: [UInt8]

    public init(id: UInt16, data: [UInt8]) {
        self.id = id
        self.data = data
    }
}

/// Decoded delta emitted from a single Tesla Model 3 / Model Y Vehicle/Chassis CAN frame.
public struct DecodedCanPatch: Equatable, Sendable {
    public var leftTurnActive: Bool?
    public var rightTurnActive: Bool?
    public var hazardActive: Bool?
    public var lowBeamOn: Bool?
    public var highBeamOn: Bool?
    public var drlOn: Bool?
    public var fogOn: Bool?

    public var speedKph: Double?
    public var gear: ShiftGear?
    public var brakePedalPressed: Bool?
    public var accelPedalPercent: Double?
    public var regenLimited: Bool?

    public var powerKw: Double?
    public var packVoltage: Double?
    public var packCurrentAmps: Double?
    public var uiSocPercent: Double?
    public var nominalRemainingKwh: Double?
    public var fullPackKwh: Double?

    public var autopilotState: AutopilotMode?
    public var blindSpotLeft: BlindSpotLevel?
    public var blindSpotRight: BlindSpotLevel?
    public var speedLimitKph: Int?
    public var forwardCollisionWarning: Bool?
    public var laneDepartureWarning: LaneWarningSide?
    public var steeringAngleDeg: Double?

    public init() {}
}

/// Verified Tesla Model 3 / Model Y (2019–2026+) VehicleBus & ChassisBus CAN DBC signal decoder.
/// Bit offsets and scaling factors verified against Model3CAN.dbc (Intel little-endian `@1+` / `@1-`).
public enum TeslaCanDbcDecoder {
    public enum FrameID: UInt16, CaseIterable, Sendable {
        case driveSystemStatus = 0x118  // 280: DI_gear, DI_brakePedalState, DI_accelPedalPos, DI_regenLight
        case steeringAngle = 0x129      // 297: SteeringAngle129
        case hvBattAmpVolt = 0x132      // 306: BattVoltage132, SmoothBattCurrent132 -> Power kW
        case diSpeed = 0x257            // 599: DI_vehicleSpeed, DI_uiSpeed
        case bmsSoc = 0x292             // 658: SOCUI292
        case bmsEnergyStatus = 0x352    // 850: BMS_nominalFullPackEnergy, BMS_nominalEnergyRemaining
        case dasStatus = 0x399          // 921: DAS_autopilotState, blindSpotRearLeft/Right, fusedSpeedLimit, FCW, LDW
        case vcFrontLighting = 0x3F5    // 1013: VCFRONT_indicatorLeft/RightRequest, hazard, lowBeam, highBeam, DRL, fog
    }

    /// Extracts an Intel little-endian unsigned signal (`@1+`) starting at `startBit` with `length` bits.
    public static func extractUnsignedLE(_ bytes: [UInt8], startBit: Int, length: Int) -> UInt64 {
        guard length > 0, length <= 64, startBit >= 0, (startBit + length) <= bytes.count * 8 else {
            return 0
        }
        var raw: UInt64 = 0
        let count = min(bytes.count, 8)
        for i in 0..<count {
            raw |= UInt64(bytes[i]) << (i * 8)
        }
        let mask: UInt64 = length == 64 ? UInt64.max : ((UInt64(1) << length) - 1)
        return (raw >> startBit) & mask
    }

    /// Extracts an Intel little-endian two's-complement signed signal (`@1-`).
    public static func extractSignedLE(_ bytes: [UInt8], startBit: Int, length: Int) -> Int64 {
        let unsigned = extractUnsignedLE(bytes, startBit: startBit, length: length)
        guard length > 0, length < 64 else { return Int64(bitPattern: unsigned) }
        let signBit = UInt64(1) << (length - 1)
        if (unsigned & signBit) != 0 {
            let extendMask = ~((UInt64(1) << length) - 1)
            return Int64(bitPattern: unsigned | extendMask)
        }
        return Int64(unsigned)
    }

    /// Decodes a single passive CAN frame into a typed `DecodedCanPatch`.
    /// Returns `nil` for frames not consumed by the instrument cluster.
    public static func decode(_ frame: CanFrame) -> DecodedCanPatch? {
        guard let knownId = FrameID(rawValue: frame.id) else {
            return nil
        }

        var patch = DecodedCanPatch()
        let b = frame.data

        switch knownId {
        case .vcFrontLighting:
            // BO_ 1013 ID3F5VCFRONT_lighting: 8 VehicleBus
            guard b.count >= 6 else { return nil }
            let indLeft = extractUnsignedLE(b, startBit: 0, length: 2)   // 0=OFF, 1=ACTIVE_LOW, 2=ACTIVE_HIGH
            let indRight = extractUnsignedLE(b, startBit: 2, length: 2)
            let hazard = extractUnsignedLE(b, startBit: 4, length: 4)    // 0=NONE, >0=HAZARD
            let lowL = extractUnsignedLE(b, startBit: 28, length: 2)
            let lowR = extractUnsignedLE(b, startBit: 30, length: 2)
            let highL = extractUnsignedLE(b, startBit: 32, length: 2)
            let highR = extractUnsignedLE(b, startBit: 34, length: 2)
            let drlL = extractUnsignedLE(b, startBit: 36, length: 2)
            let drlR = extractUnsignedLE(b, startBit: 38, length: 2)
            let fogL = extractUnsignedLE(b, startBit: 40, length: 2)
            let fogR = extractUnsignedLE(b, startBit: 42, length: 2)

            patch.hazardActive = hazard != 0
            patch.leftTurnActive = (indLeft == 1 || indLeft == 2) || (hazard != 0)
            patch.rightTurnActive = (indRight == 1 || indRight == 2) || (hazard != 0)
            patch.lowBeamOn = (lowL == 1 || lowR == 1)
            patch.highBeamOn = (highL == 1 || highR == 1)
            patch.drlOn = (drlL == 1 || drlR == 1)
            patch.fogOn = (fogL == 1 || fogR == 1)

        case .diSpeed:
            // BO_ 599 ID257DIspeed: 8 VehicleBus
            // DI_vehicleSpeed: 12|12@1+ (0.08,-40) kph
            guard b.count >= 4 else { return nil }
            let rawSpeed = extractUnsignedLE(b, startBit: 12, length: 12)
            let kph = Double(rawSpeed) * 0.08 - 40.0
            if kph >= -5.0 && kph <= 320.0 {
                patch.speedKph = max(0.0, kph)
            }

        case .driveSystemStatus:
            // BO_ 280 ID118DriveSystemStatus: 8 VehicleBus
            // DI_brakePedalState: 19|2@1+ (0=OFF, 1=ON)
            // DI_gear: 21|3@1+ (1=P, 2=R, 3=N, 4=D)
            // DI_regenLight: 26|1@1+
            // DI_accelPedalPos: 32|8@1+ (0.4, 0) %
            guard b.count >= 5 else { return nil }
            let brake = extractUnsignedLE(b, startBit: 19, length: 2)
            let gearRaw = extractUnsignedLE(b, startBit: 21, length: 3)
            let regenLight = extractUnsignedLE(b, startBit: 26, length: 1)
            let accelRaw = extractUnsignedLE(b, startBit: 32, length: 8)

            if brake == 0 || brake == 1 {
                patch.brakePedalPressed = (brake == 1)
            }
            switch gearRaw {
            case 1: patch.gear = .park
            case 2: patch.gear = .reverse
            case 3: patch.gear = .neutral
            case 4: patch.gear = .drive
            default: break
            }
            patch.regenLimited = (regenLight == 1)
            patch.accelPedalPercent = min(100.0, Double(accelRaw) * 0.4)

        case .hvBattAmpVolt:
            // BO_ 306 ID132HVBattAmpVolt: 8 VehicleBus
            // BattVoltage132: 0|16@1+ (0.01, 0) V
            // SmoothBattCurrent132: 16|16@1- (-0.1, 0) A  (negative sign in DBC means positive current = discharge)
            guard b.count >= 4 else { return nil }
            let vRaw = extractUnsignedLE(b, startBit: 0, length: 16)
            let iRaw = extractSignedLE(b, startBit: 16, length: 16)
            let voltage = Double(vRaw) * 0.01
            let currentAmps = Double(iRaw) * -0.1
            if voltage > 100.0 && voltage < 600.0 {
                patch.packVoltage = voltage
                patch.packCurrentAmps = currentAmps
                patch.powerKw = (voltage * currentAmps) / 1000.0
            }

        case .bmsSoc:
            // BO_ 658 ID292BMS_SOC: 8 VehicleBus
            // SOCUI292: 10|10@1+ (0.1, 0) % (1023 = SNA)
            guard b.count >= 3 else { return nil }
            let socRaw = extractUnsignedLE(b, startBit: 10, length: 10)
            if socRaw != 1023 {
                patch.uiSocPercent = min(100.0, Double(socRaw) * 0.1)
            }

        case .bmsEnergyStatus:
            // BO_ 850 ID352BMS_energyStatus: 8 VehicleBus
            // BMS_nominalFullPackEnergy: 0|11@1+ (0.1, 0) kWh
            // BMS_nominalEnergyRemaining: 11|11@1+ (0.1, 0) kWh
            guard b.count >= 4 else { return nil }
            let fullRaw = extractUnsignedLE(b, startBit: 0, length: 11)
            let remRaw = extractUnsignedLE(b, startBit: 11, length: 11)
            if fullRaw != 2047 { patch.fullPackKwh = Double(fullRaw) * 0.1 }
            if remRaw != 2047 { patch.nominalRemainingKwh = Double(remRaw) * 0.1 }

        case .dasStatus:
            // BO_ 921 ID399DAS_status: 8 ChassisBus
            // DAS_autopilotState: 0|4@1+ (2=AVAILABLE, 3=ACTIVE_NOMINAL, 4=ACTIVE_RESTRICTED, 5=ACTIVE_NAV, 8/9=ABORTING)
            // DAS_blindSpotRearLeft: 4|2@1+ (0=NONE, 1=WARN1, 2=WARN2)
            // DAS_blindSpotRearRight: 6|2@1+
            // DAS_fusedSpeedLimit: 8|5@1+ (5, 0) (0=SNA, 31=NONE)
            // DAS_forwardCollisionWarning: 22|2@1+ (1=FCW)
            // DAS_laneDepartureWarning: 37|3@1+ (1/3=LEFT, 2/4=RIGHT)
            guard b.count >= 6 else { return nil }
            let apRaw = extractUnsignedLE(b, startBit: 0, length: 4)
            let bsLeft = extractUnsignedLE(b, startBit: 4, length: 2)
            let bsRight = extractUnsignedLE(b, startBit: 6, length: 2)
            let limitRaw = extractUnsignedLE(b, startBit: 8, length: 5)
            let fcwRaw = extractUnsignedLE(b, startBit: 22, length: 2)
            let ldwRaw = extractUnsignedLE(b, startBit: 37, length: 3)

            switch apRaw {
            case 2: patch.autopilotState = .available
            case 3: patch.autopilotState = .activeNominal
            case 4: patch.autopilotState = .restricted
            case 5: patch.autopilotState = .activeNav
            case 8, 9: patch.autopilotState = .aborting
            default: patch.autopilotState = .unavailable
            }

            if bsLeft <= 2 { patch.blindSpotLeft = BlindSpotLevel(rawValue: Int(bsLeft)) ?? BlindSpotLevel.none }
            if bsRight <= 2 { patch.blindSpotRight = BlindSpotLevel(rawValue: Int(bsRight)) ?? BlindSpotLevel.none }
            if limitRaw > 0 && limitRaw < 31 {
                patch.speedLimitKph = Int(limitRaw) * 5
            }
            patch.forwardCollisionWarning = (fcwRaw == 1)
            switch ldwRaw {
            case 1, 3: patch.laneDepartureWarning = .left
            case 2, 4: patch.laneDepartureWarning = .right
            default: patch.laneDepartureWarning = LaneWarningSide.none
            }

        case .steeringAngle:
            // BO_ 297 ID129SteeringAngle: 8 VehicleBus
            // SteeringAngle129: 16|14@1+ (0.1, -819.2) Deg
            guard b.count >= 4 else { return nil }
            let rawAngle = extractUnsignedLE(b, startBit: 16, length: 14)
            patch.steeringAngleDeg = Double(rawAngle) * 0.1 - 819.2
        }

        return patch
    }
}
