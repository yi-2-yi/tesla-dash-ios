import Foundation

/// Active telemetry transport sources feeding the read-only cluster.
public enum TelemetrySource: String, Codable, Sendable, CaseIterable {
    case simulator = "SIM"
    case teslaBLE = "BLE"
    case silentCAN = "CAN"
    case dualFusion = "BLE+CAN"
}

/// Vehicle transmission gear state.
public enum ShiftGear: String, Codable, Sendable, CaseIterable {
    case park = "P"
    case reverse = "R"
    case neutral = "N"
    case drive = "D"
    case unknown = "-"
}

/// Turn indicator & hazard state (sourced from Silent CAN 0x3F5 or Simulator).
public struct TurnSignalState: Equatable, Sendable {
    public var leftActive: Bool
    public var rightActive: Bool
    public var hazardActive: Bool
    public var sourceAvailable: Bool

    public init(
        leftActive: Bool = false,
        rightActive: Bool = false,
        hazardActive: Bool = false,
        sourceAvailable: Bool = false
    ) {
        self.leftActive = leftActive
        self.rightActive = rightActive
        self.hazardActive = hazardActive
        self.sourceAvailable = sourceAvailable
    }

    public var isAnyActive: Bool {
        leftActive || rightActive || hazardActive
    }
}

/// Exterior lighting & safety indicator state (sourced from Silent CAN 0x3F5 / 0x399).
public struct LightingAndAssistState: Equatable, Sendable {
    public var drlOn: Bool = true
    public var lowBeamOn: Bool = false
    public var highBeamOn: Bool = false
    public var fogLightsOn: Bool = false
    public var brakePedalPressed: Bool = false
    public var regenLimited: Bool = false
    public var autopilotState: AutopilotMode = .unavailable
    public var blindSpotLeft: BlindSpotLevel = .none
    public var blindSpotRight: BlindSpotLevel = .none
    public var forwardCollisionWarning: Bool = false
    public var laneDepartureWarning: LaneWarningSide = .none
    public var steeringAngleDeg: Double = 0
    public var speedLimitKph: Int? = nil

    public init() {}
}

public enum AutopilotMode: String, Codable, Sendable {
    case unavailable
    case available
    case activeNominal
    case activeNav
    case restricted
    case aborting

    public var isEngaged: Bool {
        self == .activeNominal || self == .activeNav || self == .restricted
    }
}

public enum BlindSpotLevel: Int, Codable, Sendable {
    case none = 0
    case caution = 1
    case critical = 2
}

public enum LaneWarningSide: String, Codable, Sendable {
    case none
    case left
    case right
}

/// Battery & charging telemetry (BLE ChargeState + CAN 0x292 / 0x352 / 0x132).
public struct BatteryTelemetry: Equatable, Sendable {
    public var socPercent: Double = 0
    public var usableSocPercent: Double = 0
    public var ratedRangeKm: Double = 0
    public var estRangeKm: Double = 0
    public var chargeLimitPercent: Int = 80
    public var isCharging: Bool = false
    public var isSupercharging: Bool = false
    public var chargerPowerKw: Double = 0
    public var minutesToChargeLimit: Int? = nil
    public var packVoltage: Double? = nil
    public var packCurrentAmps: Double? = nil
    public var nominalRemainingKwh: Double? = nil
    public var fullPackKwh: Double? = nil

    public init() {}
}

/// Active navigation destination synced from Tesla BLE DriveState.
public struct NavigationTelemetry: Equatable, Sendable {
    public var isActive: Bool = false
    public var destinationName: String = ""
    public var minutesToArrival: Double = 0
    public var kmToArrival: Double = 0
    public var trafficDelayMinutes: Double = 0
    public var arrivalEnergyPercent: Double? = nil
    public var destinationLatitude: Double? = nil
    public var destinationLongitude: Double? = nil

    public init() {}
}

/// Vehicle GPS coordinate telemetry (Tesla BLE LocationState or iPhone CoreLocation fallback).
public struct LocationTelemetry: Equatable, Sendable {
    public var latitude: Double = 37.3346
    public var longitude: Double = -122.0090
    public var headingDeg: Double = 0
    public var isGCJ02Corrected: Bool = false
    public var locationLabel: String = ""
    public var updatedAt: Date = .distantPast

    public init() {}
}

/// 4-wheel TPMS pressure readings in Bar (Tesla BLE TirePressureState).
public struct TirePressureTelemetry: Equatable, Sendable {
    public var frontLeftBar: Double? = nil
    public var frontRightBar: Double? = nil
    public var rearLeftBar: Double? = nil
    public var rearRightBar: Double? = nil
    public var warningFL: Bool = false
    public var warningFR: Bool = false
    public var warningRL: Bool = false
    public var warningRR: Bool = false
    public var recommendedFrontBar: Double = 2.9
    public var recommendedRearBar: Double = 2.9

    public init() {}

    public var hasAnyWarning: Bool {
        warningFL || warningFR || warningRL || warningRR
    }
}

/// Door, trunk, frunk, charge port & lock status (read-only from VCSEC & BLE ClosuresState).
public struct ClosuresTelemetry: Equatable, Sendable {
    public var frontLeftDoorOpen: Bool = false
    public var frontRightDoorOpen: Bool = false
    public var rearLeftDoorOpen: Bool = false
    public var rearRightDoorOpen: Bool = false
    public var frontTrunkOpen: Bool = false
    public var rearTrunkOpen: Bool = false
    public var chargePortOpen: Bool = false
    public var locked: Bool = false
    public var sentryActive: Bool = false

    public init() {}

    public var anyDoorOrTrunkOpen: Bool {
        frontLeftDoorOpen || frontRightDoorOpen || rearLeftDoorOpen || rearRightDoorOpen || frontTrunkOpen || rearTrunkOpen
    }
}

/// Read-only media now-playing metadata (display only; zero remote playback controls).
public struct ReadOnlyMediaInfo: Equatable, Sendable {
    public var title: String = ""
    public var artist: String = ""
    public var isPlaying: Bool = false

    public init() {}
}

/// Speed unit display preference (UI only; never sent to car).
public enum SpeedUnit: String, Codable, Sendable, CaseIterable {
    case kph = "km/h"
    case mph = "mph"

    public func convert(fromKph kph: Double) -> Double {
        switch self {
        case .kph: return kph
        case .mph: return kph * 0.621371
        }
    }

    public var distanceLabel: String {
        switch self {
        case .kph: return "km"
        case .mph: return "mi"
        }
    }

    public func convertDistance(fromKm km: Double) -> Double {
        switch self {
        case .kph: return km
        case .mph: return km * 0.621371
        }
    }
}

/// Pressure unit display preference (UI only).
public enum PressureUnit: String, Codable, Sendable, CaseIterable {
    case bar = "BAR"
    case psi = "PSI"

    public func format(bar: Double?) -> String {
        guard let bar else { return "--" }
        switch self {
        case .bar: return String(format: "%.1f", bar)
        case .psi: return String(format: "%.0f", bar * 14.5038)
        }
    }
}

/// Unified, immutable snapshot of all read-only vehicle telemetry rendered by the dashboard.
public struct TelemetrySnapshot: Equatable, Sendable {
    public var source: TelemetrySource = .simulator
    public var speedKph: Double = 0
    public var powerKw: Double = 0 // Positive = acceleration/discharge, Negative = regen braking
    public var accelPedalPercent: Double = 0
    public var gear: ShiftGear = .park
    public var odometerKm: Double = 0
    public var insideTempC: Double? = nil
    public var outsideTempC: Double? = nil

    public var turnSignals: TurnSignalState = TurnSignalState()
    public var assist: LightingAndAssistState = LightingAndAssistState()
    public var battery: BatteryTelemetry = BatteryTelemetry()
    public var navigation: NavigationTelemetry = NavigationTelemetry()
    public var location: LocationTelemetry = LocationTelemetry()
    public var tires: TirePressureTelemetry = TirePressureTelemetry()
    public var closures: ClosuresTelemetry = ClosuresTelemetry()
    public var media: ReadOnlyMediaInfo = ReadOnlyMediaInfo()

    public var bleConnected: Bool = false
    public var canConnected: Bool = false
    public var bleFrequencyHz: Double = 0
    public var canFrequencyHz: Double = 0
    public var lastUpdated: Date = .now

    public init() {}
}
