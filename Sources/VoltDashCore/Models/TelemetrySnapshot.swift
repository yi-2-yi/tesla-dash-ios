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
    public var socPercent: Double
    public var usableSocPercent: Double
    public var ratedRangeKm: Double
    public var estRangeKm: Double
    public var chargeLimitPercent: Int
    public var isCharging: Bool
    public var isSupercharging: Bool
    public var chargerPowerKw: Double
    public var minutesToChargeLimit: Int?
    public var packVoltage: Double?
    public var packCurrentAmps: Double?
    public var nominalRemainingKwh: Double?
    public var fullPackKwh: Double?

    public init(
        socPercent: Double = 0,
        usableSocPercent: Double = 0,
        ratedRangeKm: Double = 0,
        estRangeKm: Double = 0,
        chargeLimitPercent: Int = 80,
        isCharging: Bool = false,
        isSupercharging: Bool = false,
        chargerPowerKw: Double = 0,
        minutesToChargeLimit: Int? = nil,
        packVoltage: Double? = nil,
        packCurrentAmps: Double? = nil,
        nominalRemainingKwh: Double? = nil,
        fullPackKwh: Double? = nil
    ) {
        self.socPercent = socPercent
        self.usableSocPercent = usableSocPercent
        self.ratedRangeKm = ratedRangeKm
        self.estRangeKm = estRangeKm
        self.chargeLimitPercent = chargeLimitPercent
        self.isCharging = isCharging
        self.isSupercharging = isSupercharging
        self.chargerPowerKw = chargerPowerKw
        self.minutesToChargeLimit = minutesToChargeLimit
        self.packVoltage = packVoltage
        self.packCurrentAmps = packCurrentAmps
        self.nominalRemainingKwh = nominalRemainingKwh
        self.fullPackKwh = fullPackKwh
    }
}

/// Active navigation destination synced from Tesla BLE DriveState.
public struct NavigationTelemetry: Equatable, Sendable {
    public var isActive: Bool
    public var destinationName: String
    public var minutesToArrival: Double
    public var kmToArrival: Double
    public var trafficDelayMinutes: Double
    public var arrivalEnergyPercent: Double?
    public var destinationLatitude: Double?
    public var destinationLongitude: Double?

    public init(
        isActive: Bool = false,
        destinationName: String = "",
        minutesToArrival: Double = 0,
        kmToArrival: Double = 0,
        trafficDelayMinutes: Double = 0,
        arrivalEnergyPercent: Double? = nil,
        destinationLatitude: Double? = nil,
        destinationLongitude: Double? = nil
    ) {
        self.isActive = isActive
        self.destinationName = destinationName
        self.minutesToArrival = minutesToArrival
        self.kmToArrival = kmToArrival
        self.trafficDelayMinutes = trafficDelayMinutes
        self.arrivalEnergyPercent = arrivalEnergyPercent
        self.destinationLatitude = destinationLatitude
        self.destinationLongitude = destinationLongitude
    }
}

/// Vehicle GPS coordinate telemetry (Tesla BLE LocationState or iPhone CoreLocation fallback).
public struct LocationTelemetry: Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var headingDeg: Double
    public var isGCJ02Corrected: Bool
    public var locationLabel: String
    public var isValid: Bool
    public var updatedAt: Date

    public init(
        latitude: Double = 0,
        longitude: Double = 0,
        headingDeg: Double = 0,
        isGCJ02Corrected: Bool = false,
        locationLabel: String = "",
        isValid: Bool = false,
        updatedAt: Date = .distantPast
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.headingDeg = headingDeg
        self.isGCJ02Corrected = isGCJ02Corrected
        self.locationLabel = locationLabel
        self.isValid = isValid
        self.updatedAt = updatedAt
    }
}

/// 4-wheel TPMS pressure readings in Bar (Tesla BLE TirePressureState).
public struct TirePressureTelemetry: Equatable, Sendable {
    public var frontLeftBar: Double?
    public var frontRightBar: Double?
    public var rearLeftBar: Double?
    public var rearRightBar: Double?
    public var warningFL: Bool
    public var warningFR: Bool
    public var warningRL: Bool
    public var warningRR: Bool
    public var recommendedFrontBar: Double
    public var recommendedRearBar: Double

    public init(
        frontLeftBar: Double? = nil,
        frontRightBar: Double? = nil,
        rearLeftBar: Double? = nil,
        rearRightBar: Double? = nil,
        warningFL: Bool = false,
        warningFR: Bool = false,
        warningRL: Bool = false,
        warningRR: Bool = false,
        recommendedFrontBar: Double = 2.9,
        recommendedRearBar: Double = 2.9
    ) {
        self.frontLeftBar = frontLeftBar
        self.frontRightBar = frontRightBar
        self.rearLeftBar = rearLeftBar
        self.rearRightBar = rearRightBar
        self.warningFL = warningFL
        self.warningFR = warningFR
        self.warningRL = warningRL
        self.warningRR = warningRR
        self.recommendedFrontBar = recommendedFrontBar
        self.recommendedRearBar = recommendedRearBar
    }

    public var hasAnyWarning: Bool {
        warningFL || warningFR || warningRL || warningRR
    }
}

/// Door, trunk, frunk, charge port & lock status (read-only from VCSEC & BLE ClosuresState).
public struct ClosuresTelemetry: Equatable, Sendable {
    public var frontLeftDoorOpen: Bool
    public var frontRightDoorOpen: Bool
    public var rearLeftDoorOpen: Bool
    public var rearRightDoorOpen: Bool
    public var frontTrunkOpen: Bool
    public var rearTrunkOpen: Bool
    public var chargePortOpen: Bool
    public var locked: Bool
    public var sentryActive: Bool

    public init(
        frontLeftDoorOpen: Bool = false,
        frontRightDoorOpen: Bool = false,
        rearLeftDoorOpen: Bool = false,
        rearRightDoorOpen: Bool = false,
        frontTrunkOpen: Bool = false,
        rearTrunkOpen: Bool = false,
        chargePortOpen: Bool = false,
        locked: Bool = false,
        sentryActive: Bool = false
    ) {
        self.frontLeftDoorOpen = frontLeftDoorOpen
        self.frontRightDoorOpen = frontRightDoorOpen
        self.rearLeftDoorOpen = rearLeftDoorOpen
        self.rearRightDoorOpen = rearRightDoorOpen
        self.frontTrunkOpen = frontTrunkOpen
        self.rearTrunkOpen = rearTrunkOpen
        self.chargePortOpen = chargePortOpen
        self.locked = locked
        self.sentryActive = sentryActive
    }

    public var anyDoorOrTrunkOpen: Bool {
        frontLeftDoorOpen || frontRightDoorOpen || rearLeftDoorOpen || rearRightDoorOpen || frontTrunkOpen || rearTrunkOpen
    }
}

/// Read-only media now-playing metadata (display only; zero remote playback controls).
public struct ReadOnlyMediaInfo: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var isPlaying: Bool

    public init(title: String = "", artist: String = "", isPlaying: Bool = false) {
        self.title = title
        self.artist = artist
        self.isPlaying = isPlaying
    }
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
