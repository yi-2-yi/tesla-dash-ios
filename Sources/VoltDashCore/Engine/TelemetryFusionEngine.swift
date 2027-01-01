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
/// - **GPS Location**: Smooth 1Hz+ iPhone CoreLocation is preferred for 3D MapKit camera & routing whenever fresh
///   (< 3.0s) because CoreLocation updates smoothly and matches Apple MapKit's native datum; valid Tesla BLE
///   `LocationState` seamlessly fills in when CoreLocation is unavailable or in China GCJ-02 mode.
public final class TelemetryFusionEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot = TelemetrySnapshot()

    private var lastCanFrameTime: Date = .distantPast
    private var lastBlePacketTime: Date = .distantPast
    private var lastPhoneLocationTime: Date = .distantPast
    private var lastBleLocationTime: Date = .distantPast
    private let canFreshnessWindow: TimeInterval = 1.5
    private let phoneLocationFreshnessWindow: TimeInterval = 3.0

    public init() {}

    public func currentSnapshot() -> TelemetrySnapshot {
        lock.withLock { snapshot }
    }

    /// Clears all simulator/demo coordinates, routes, and readings before switching to a live vehicle.
    @discardableResult
    public func resetForLiveVehicle(bleConnected: Bool = false, canConnected: Bool = false) -> TelemetrySnapshot {
        lock.withLock {
            var fresh = TelemetrySnapshot()
            fresh.bleConnected = bleConnected
            fresh.canConnected = canConnected
            fresh.source = Self.resolveSource(ble: bleConnected, can: canConnected)
            snapshot = fresh
            lastCanFrameTime = .distantPast
            lastBlePacketTime = .distantPast
            lastBleLocationTime = .distantPast
            lastPhoneLocationTime = .distantPast
            return snapshot
        }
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
            snapshot.source = Self.resolveSource(ble: snapshot.bleConnected, can: snapshot.canConnected)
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
            if let tires = patch.tires { snapshot.tires = tires }
            if let closures = patch.closures { snapshot.closures = closures }
            if let media = patch.media { snapshot.media = media }

            // Navigation: update when active, AND clear when a DriveState reply reports no active route.
            if let nav = patch.navigation {
                snapshot.navigation = nav
            } else if patch.didDecodeDriveState {
                snapshot.navigation = NavigationTelemetry()
            }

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

            // Location: ONLY apply BLE LocationState if it carries real valid coordinates AND either
            // phone GPS isn't currently fresh OR Tesla provided China GCJ-02 corrected coordinates.
            if let loc = patch.location, loc.isValid {
                let phoneFresh = now.timeIntervalSince(lastPhoneLocationTime) < phoneLocationFreshnessWindow
                if !phoneFresh || !snapshot.location.isValid || loc.isGCJ02Corrected {
                    let keepHeading = (loc.headingDeg == 0 && snapshot.location.headingDeg > 0) ? snapshot.location.headingDeg : loc.headingDeg
                    snapshot.location = loc
                    snapshot.location.headingDeg = keepHeading
                    lastBleLocationTime = now
                }
            } else if let label = patch.locationLabel, !label.isEmpty {
                snapshot.location.locationLabel = label
            }

            snapshot.lastUpdated = now
            snapshot.source = Self.resolveSource(ble: snapshot.bleConnected, can: snapshot.canConnected)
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
            snapshot.source = Self.resolveSource(ble: snapshot.bleConnected, can: snapshot.canConnected)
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
            snapshot.source = Self.resolveSource(ble: snapshot.bleConnected, can: snapshot.canConnected)
            return snapshot
        }
    }

    /// Merges smooth iPhone CoreLocation coordinates/heading for silky 3D MapKit tracking & routing.
    @discardableResult
    public func ingestPhoneLocation(latitude: Double, longitude: Double, headingDeg: Double, now: Date = .now) -> TelemetrySnapshot {
        lock.withLock {
            guard latitude >= -90, latitude <= 90, longitude >= -180, longitude <= 180,
                  abs(latitude) > 0.001 || abs(longitude) > 0.001 else {
                return snapshot
            }
            lastPhoneLocationTime = now
            // In Mainland China, Tesla provides GCJ-02 corrected coordinates matching Apple MapKit tiles.
            // Do not fight fresh China GCJ-02 fixes with raw WGS-84 iPhone coordinates (would jump ~500m).
            let hasFreshChinaGCJ02 = snapshot.location.isValid
                && snapshot.location.isGCJ02Corrected
                && now.timeIntervalSince(lastBleLocationTime) < 5.0
            if !hasFreshChinaGCJ02 {
                snapshot.location.latitude = latitude
                snapshot.location.longitude = longitude
                snapshot.location.isGCJ02Corrected = false
                snapshot.location.isValid = true
            }
            if headingDeg >= 0 {
                snapshot.location.headingDeg = headingDeg
            }
            snapshot.location.updatedAt = now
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

    private static func resolveSource(ble: Bool, can: Bool) -> TelemetrySource {
        switch (ble, can) {
        case (true, true): return .dualFusion
        case (true, false): return .teslaBLE
        case (false, true): return .silentCAN
        case (false, false): return .simulator
        }
    }
}
