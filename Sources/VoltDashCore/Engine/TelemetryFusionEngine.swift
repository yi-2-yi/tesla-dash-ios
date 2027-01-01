import Foundation

/// Fuses read-only telemetry from Tesla BLE (`ROLE_VEHICLE_MONITOR`), Passive Silent CAN (`ATCSM0`),
/// and iPhone CoreLocation into a single conflict-free `TelemetrySnapshot`.
///
/// Channel Priority Rules:
/// - **Silent CAN** (50–100Hz): Wins for Turn Signals, Hazard, Headlights, Blind-Spot, Autopilot, Brake,
///   Steering Angle, Speed, Gear, and instantaneous HV Power whenever fresh (< 1.5s).
/// - **Tesla BLE** (~3Hz): Provides Range, Charge Limit, Charging Power, Synced Navigation Destination / ETA /
///   Arrival SoC, TPMS 4-Wheel Pressure, Doors/Trunks/Sentry, Cabin & Outside Temps, Odometer, Media Info,
///   and serves as zero-hardware primary source for Speed, Gear, Power, and SoC when CAN is absent.
/// - **iPhone GPS (CoreLocation)**: Provides smooth 60fps heading/coordinates for Full-Screen MapKit when
///   Tesla BLE LocationState hasn't refreshed within 1.5s.
public final class TelemetryFusionEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot = TelemetrySnapshot()

    private var lastCanFrameTime: Date = .distantPast
    private var lastBlePacketTime: Date = .distantPast
    private var lastBleLocationTime: Date = .distantPast
    private let canFreshnessWindow: TimeInterval = 1.5
    private let bleLocationFreshnessWindow: TimeInterval = 1.5

    public init() {}

    public func currentSnapshot() -> TelemetrySnapshot {
        lock.withLock { snapshot }
    }

    public func setConnectionState(bleConnected: Bool? = nil, canConnected: Bool? = nil, bleHz: Double? = nil, canHz: Double? = nil) -> TelemetrySnapshot {
        lock.withLock {
            if let bleConnected { snapshot.bleConnected = bleConnected }
            if let canConnected {
                snapshot.canConnected = canConnected
                if !canConnected {
                    snapshot.turnSignals.sourceAvailable = false
                    snapshot.turnSignals.leftActive = false
                    snapshot.turnSignals.rightActive = false
                    snapshot.turnSignals.hazardActive = false
                }
            }
            if let bleHz { snapshot.bleFrequencyHz = bleHz }
            if let canHz { snapshot.canFrequencyHz = canHz }
            updateActiveSource()
            return snapshot
        }
    }

    /// Merges a decoded Tesla BLE `VehicleData` patch.
    @discardableResult
    public func ingestBleVehicleData(_ patch: DecodedVehicleDataPatch, now: Date = .now) -> TelemetrySnapshot {
        lock.withLock {
            lastBlePacketTime = now
            let canIsFresh = now.timeIntervalSince(lastCanFrameTime) < canFreshnessWindow

            if !canIsFresh {
                if let speed = patch.speedKph { snapshot.speedKph = speed }
                if let power = patch.powerKw { snapshot.powerKw = power }
                if let gear = patch.gear { snapshot.gear = gear }
            }

            if let odo = patch.odometerKm { snapshot.odometerKm = odo }
            if let inside = patch.insideTempC { snapshot.insideTempC = inside }
            if let outside = patch.outsideTempC { snapshot.outsideTempC = outside }
            if let nav = patch.navigation { snapshot.navigation = nav }
            if let tires = patch.tires { snapshot.tires = tires }
            if let closures = patch.closures { snapshot.closures = closures }
            if let media = patch.media { snapshot.media = media }

            if let bleBattery = patch.battery {
                let prevVoltage = snapshot.battery.packVoltage
                let prevCurrent = snapshot.battery.packCurrentAmps
                let prevRemKwh = snapshot.battery.nominalRemainingKwh
                let prevFullKwh = snapshot.battery.fullPackKwh
                let prevCanSoc = snapshot.battery.socPercent

                snapshot.battery = bleBattery
                if canIsFresh {
                    snapshot.battery.socPercent = prevCanSoc > 0 ? prevCanSoc : bleBattery.socPercent
                    snapshot.battery.packVoltage = prevVoltage ?? bleBattery.packVoltage
                    snapshot.battery.packCurrentAmps = prevCurrent ?? bleBattery.packCurrentAmps
                    snapshot.battery.nominalRemainingKwh = prevRemKwh
                    snapshot.battery.fullPackKwh = prevFullKwh
                }
            }

            if let loc = patch.location, abs(loc.latitude) > 0.001 || abs(loc.longitude) > 0.001 {
                snapshot.location = loc
                lastBleLocationTime = now
            }

            snapshot.lastUpdated = now
            updateActiveSource()
            return snapshot
        }
    }

    /// Merges passive VCSEC broadcast closure/lock statuses.
    @discardableResult
    public func ingestVCSECStatus(_ status: DecodedVCSECStatus, now: Date = .now) -> TelemetrySnapshot {
        lock.withLock {
            lastBlePacketTime = now
            if let closures = status.closures {
                snapshot.closures = closures
            }
            snapshot.lastUpdated = now
            updateActiveSource()
            return snapshot
        }
    }

    /// Merges a decoded Silent CAN frame patch (high priority for real-time turn signals, speed, power, assist).
    @discardableResult
    public func ingestCanPatch(_ patch: DecodedCanPatch, now: Date = .now) -> TelemetrySnapshot {
        lock.withLock {
            lastCanFrameTime = now
            snapshot.turnSignals.sourceAvailable = true

            if let left = patch.leftTurnActive { snapshot.turnSignals.leftActive = left }
            if let right = patch.rightTurnActive { snapshot.turnSignals.rightActive = right }
            if let hazard = patch.hazardActive { snapshot.turnSignals.hazardActive = hazard }

            if let low = patch.lowBeamOn { snapshot.assist.lowBeamOn = low }
            if let high = patch.highBeamOn { snapshot.assist.highBeamOn = high }
            if let drl = patch.drlOn { snapshot.assist.drlOn = drl }
            if let fog = patch.fogOn { snapshot.assist.fogLightsOn = fog }

            if let speed = patch.speedKph { snapshot.speedKph = speed }
            if let gear = patch.gear { snapshot.gear = gear }
            if let brake = patch.brakePedalPressed { snapshot.assist.brakePedalPressed = brake }
            if let accel = patch.accelPedalPercent { snapshot.accelPedalPercent = accel }
            if let regenLim = patch.regenLimited { snapshot.assist.regenLimited = regenLim }

            if let kw = patch.powerKw { snapshot.powerKw = kw }
            if let v = patch.packVoltage { snapshot.battery.packVoltage = v }
            if let a = patch.packCurrentAmps { snapshot.battery.packCurrentAmps = a }
            if let soc = patch.uiSocPercent { snapshot.battery.socPercent = soc }
            if let rem = patch.nominalRemainingKwh { snapshot.battery.nominalRemainingKwh = rem }
            if let full = patch.fullPackKwh { snapshot.battery.fullPackKwh = full }

            if let ap = patch.autopilotState { snapshot.assist.autopilotState = ap }
            if let bsl = patch.blindSpotLeft { snapshot.assist.blindSpotLeft = bsl }
            if let bsr = patch.blindSpotRight { snapshot.assist.blindSpotRight = bsr }
            if let limit = patch.speedLimitKph { snapshot.assist.speedLimitKph = limit }
            if let fcw = patch.forwardCollisionWarning { snapshot.assist.forwardCollisionWarning = fcw }
            if let ldw = patch.laneDepartureWarning { snapshot.assist.laneDepartureWarning = ldw }
            if let steer = patch.steeringAngleDeg { snapshot.assist.steeringAngleDeg = steer }

            snapshot.lastUpdated = now
            updateActiveSource()
            return snapshot
        }
    }

    /// Merges smooth iPhone CoreLocation coordinates/heading when vehicle BLE GPS is absent or stale.
    @discardableResult
    public func ingestPhoneLocation(latitude: Double, longitude: Double, headingDeg: Double, now: Date = .now) -> TelemetrySnapshot {
        lock.withLock {
            if now.timeIntervalSince(lastBleLocationTime) >= bleLocationFreshnessWindow {
                snapshot.location.latitude = latitude
                snapshot.location.longitude = longitude
                if headingDeg >= 0 {
                    snapshot.location.headingDeg = headingDeg
                }
                snapshot.location.updatedAt = now
            }
            return snapshot
        }
    }

    /// Directly replaces snapshot in Simulator/Demo mode.
    @discardableResult
    public func replaceWithSimulatorSnapshot(_ sim: TelemetrySnapshot) -> TelemetrySnapshot {
        lock.withLock {
            snapshot = sim
            return snapshot
        }
    }

    private func updateActiveSource() {
        switch (snapshot.bleConnected, snapshot.canConnected) {
        case (true, true): snapshot.source = .dualFusion
        case (true, false): snapshot.source = .teslaBLE
        case (false, true): snapshot.source = .silentCAN
        case (false, false): snapshot.source = .simulator
        }
    }
}
