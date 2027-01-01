import Foundation
import VoltDashCore

/// Built-in realistic driving scenario presets so owners can inspect every signal
/// (turn signals, blind-spot, Autopilot, regen bar, synced full-screen map) without sitting in the car.
public enum DrivingScenario: String, CaseIterable, Identifiable, Sendable {
    case highwayAutopilot = "高速 AP 巡航"
    case laneChangeRight = "右变道 + 盲区"
    case urbanRegen = "城市动能回收"
    case parkedCharging = "超充驻车"

    public var id: String { rawValue }
}

/// Smooth 20Hz read-only telemetry simulator generating authentic Model 3 / Model Y driving dynamics.
@MainActor
public final class DrivingSimulatorEngine {
    public private(set) var scenario: DrivingScenario = .highwayAutopilot
    private var timerTask: Task<Void, Never>?
    private var elapsed: Double = 0
    private var manualLeftTurnOverride: Bool?
    private var manualRightTurnOverride: Bool?
    private var manualHazardOverride: Bool = false

    // Cupertino -> San Francisco I-280 scenic corridor coordinates for smooth live map motion
    private let baseLat = 37.3348
    private let baseLon = -122.0090
    private let destLat = 37.7749
    private let destLon = -122.4194

    public var onSnapshot: ((TelemetrySnapshot) -> Void)?

    public init() {}

    public func start() {
        stop()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.elapsed += 0.05
                self.onSnapshot?(self.buildSnapshot(t: self.elapsed))
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    public func stop() {
        timerTask?.cancel()
        timerTask = nil
    }

    public func setScenario(_ newScenario: DrivingScenario) {
        scenario = newScenario
        manualLeftTurnOverride = nil
        manualRightTurnOverride = nil
        manualHazardOverride = false
        onSnapshot?(buildSnapshot(t: elapsed))
    }

    public func toggleManualLeftTurn() {
        let next = !(manualLeftTurnOverride ?? false)
        manualLeftTurnOverride = next
        if next { manualRightTurnOverride = false; manualHazardOverride = false }
    }

    public func toggleManualRightTurn() {
        let next = !(manualRightTurnOverride ?? false)
        manualRightTurnOverride = next
        if next { manualLeftTurnOverride = false; manualHazardOverride = false }
    }

    public func toggleManualHazard() {
        manualHazardOverride.toggle()
        if manualHazardOverride {
            manualLeftTurnOverride = nil
            manualRightTurnOverride = nil
        }
    }

    private func buildSnapshot(t: Double) -> TelemetrySnapshot {
        var s = TelemetrySnapshot()
        s.source = .simulator
        s.bleConnected = false
        s.canConnected = false
        s.bleFrequencyHz = 3.2
        s.canFrequencyHz = 60.0
        s.odometerKm = 18426.4 + t * 0.025
        s.insideTempC = 21.5
        s.outsideTempC = 17.0

        // Tire pressure (Model Y nominal 2.9 bar)
        s.tires = TirePressureTelemetry(
            frontLeftBar: 2.9,
            frontRightBar: 2.9,
            rearLeftBar: 2.8,
            rearRightBar: 2.9,
            warningFL: false,
            warningFR: false,
            warningRL: false,
            warningRR: false,
            recommendedFrontBar: 2.9,
            recommendedRearBar: 2.9
        )

        s.closures = ClosuresTelemetry(locked: false, sentryActive: false)
        s.media = ReadOnlyMediaInfo(title: "Midnight City", artist: "M83", isPlaying: true)

        // Dynamic progress along I-280 route
        let progress = (t * 0.0012).truncatingRemainder(dividingBy: 0.85)
        s.location = LocationTelemetry(
            latitude: baseLat + (destLat - baseLat) * progress,
            longitude: baseLon + (destLon - baseLon) * progress,
            headingDeg: 326.0 + sin(t * 0.35) * 4.0,
            isGCJ02Corrected: false,
            locationLabel: "I-280 Northbound",
            isValid: true,
            updatedAt: .now
        )

        s.navigation = NavigationTelemetry(
            isActive: scenario != .parkedCharging,
            destinationName: "San Francisco Ferry Building",
            minutesToArrival: max(4, 38 - progress * 35),
            kmToArrival: max(2.1, 56.4 * (1.0 - progress)),
            trafficDelayMinutes: 2,
            arrivalEnergyPercent: 61,
            destinationLatitude: destLat,
            destinationLongitude: destLon
        )

        s.battery = BatteryTelemetry(
            socPercent: max(12, 74.0 - progress * 14.0),
            usableSocPercent: max(12, 74.0 - progress * 14.0),
            ratedRangeKm: max(60, 392.0 - progress * 68.0),
            estRangeKm: max(55, 368.0 - progress * 64.0),
            chargeLimitPercent: 80,
            isCharging: false,
            isSupercharging: false,
            chargerPowerKw: 0,
            minutesToChargeLimit: nil,
            packVoltage: 378.4,
            packCurrentAmps: 42.0,
            nominalRemainingKwh: 55.2,
            fullPackKwh: 75.0
        )

        switch scenario {
        case .highwayAutopilot:
            s.gear = .drive
            s.speedKph = 112.0 + sin(t * 0.45) * 5.0
            s.powerKw = 21.0 + sin(t * 0.9) * 14.0
            s.accelPedalPercent = 24
            s.assist.autopilotState = .activeNav
            s.assist.speedLimitKph = 120
            s.assist.lowBeamOn = true
            s.assist.drlOn = true
            s.assist.steeringAngleDeg = sin(t * 0.4) * 3.5
            let autoLeft = Int(t) % 14 >= 10
            s.turnSignals = TurnSignalState(leftActive: autoLeft, rightActive: false, hazardActive: false, sourceAvailable: true)

        case .laneChangeRight:
            s.gear = .drive
            s.speedKph = 96.0 + cos(t * 0.6) * 8.0
            s.powerKw = 48.0 + sin(t * 1.1) * 28.0
            s.accelPedalPercent = 42
            s.assist.autopilotState = .available
            s.assist.speedLimitKph = 100
            s.assist.lowBeamOn = true
            s.assist.blindSpotRight = Int(t * 1.2) % 6 < 3 ? .critical : .caution
            s.assist.steeringAngleDeg = 12.0 + sin(t * 0.8) * 5.0
            s.turnSignals = TurnSignalState(leftActive: false, rightActive: true, hazardActive: false, sourceAvailable: true)

        case .urbanRegen:
            s.gear = .drive
            let wave = sin(t * 0.7)
            s.speedKph = max(0, 42.0 + wave * 28.0)
            s.powerKw = wave < 0 ? (-48.0 * abs(wave)) : (56.0 * wave)
            s.assist.brakePedalPressed = wave < -0.78
            s.assist.autopilotState = .available
            s.assist.speedLimitKph = 60
            s.assist.lowBeamOn = false
            s.assist.drlOn = true
            s.assist.steeringAngleDeg = sin(t * 0.55) * 22.0
            s.turnSignals = TurnSignalState(
                leftActive: Int(t) % 10 < 4,
                rightActive: false,
                hazardActive: false,
                sourceAvailable: true
            )

        case .parkedCharging:
            s.gear = .park
            s.speedKph = 0
            s.powerKw = 0
            s.assist.autopilotState = .unavailable
            s.assist.speedLimitKph = nil
            s.assist.lowBeamOn = false
            s.assist.drlOn = true
            s.closures.chargePortOpen = true
            s.battery.isCharging = true
            s.battery.isSupercharging = true
            s.battery.chargerPowerKw = 148
            s.battery.minutesToChargeLimit = 14
            s.battery.socPercent = min(80.0, 52.0 + (t * 0.08).truncatingRemainder(dividingBy: 26.0))
            s.battery.ratedRangeKm = s.battery.socPercent * 5.3
            s.turnSignals = TurnSignalState(leftActive: false, rightActive: false, hazardActive: false, sourceAvailable: true)
        }

        // Apply optional manual interactive overrides (in Simulator mode only — UI testing)
        if manualHazardOverride {
            s.turnSignals.leftActive = true
            s.turnSignals.rightActive = true
            s.turnSignals.hazardActive = true
        } else {
            if let l = manualLeftTurnOverride { s.turnSignals.leftActive = l }
            if let r = manualRightTurnOverride { s.turnSignals.rightActive = r }
        }

        s.lastUpdated = .now
        return s
    }
}
