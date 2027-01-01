import Foundation
import SwiftUI
import MapKit
import Combine
import VoltDashCore

public enum DashboardViewMode: String, CaseIterable, Identifiable {
    case cluster = "仪表"
    case split = "分屏"
    case fullMap = "全屏地图"

    public var id: String { rawValue }

    public var sfSymbol: String {
        switch self {
        case .cluster: return "speedometer"
        case .split: return "rectangle.split.2x1"
        case .fullMap: return "map.fill"
        }
    }
}

public enum ThemePreference: String, CaseIterable, Identifiable {
    case dark = "深色夜行"
    case light = "日间纯白"
    case system = "跟随系统"

    public var id: String { rawValue }

    public var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

/// Central `ObservableObject` state coordinator (iOS 16.0+ compatible, including iPhone X OLED) uniting:
/// - `ReadOnlyFirewall` (Layer 3 wire audit & write blocking)
/// - `TeslaBleReadOnlyManager` (Zero-hardware BLE `ROLE_VEHICLE_MONITOR`)
/// - `CanBusSilentBleManager` (Hardware listen-only `ATCSM0` CAN dongle)
/// - `LocationHeadingProvider` (60Hz GPS + synced Apple MapKit route)
/// - `DrivingSimulatorEngine` (Demo mode when disconnected)
@MainActor
public final class DashboardCoordinator: ObservableObject {
    public let firewall = ReadOnlyFirewall()
    private let fusion = TelemetryFusionEngine()
    public let bleManager: TeslaBleReadOnlyManager
    public let canManager: CanBusSilentBleManager
    public let locationProvider = LocationHeadingProvider()
    public let simulator = DrivingSimulatorEngine()

    @Published public var snapshot = TelemetrySnapshot()
    @Published public var viewMode: DashboardViewMode = .cluster
    @Published public var themePreference: ThemePreference = .dark
    @Published public var speedUnit: SpeedUnit = .kph
    @Published public var pressureUnit: PressureUnit = .bar
    @Published public var isSimulatorActive: Bool = true
    @Published public var activeScenario: DrivingScenario = .highwayAutopilot

    @Published public var savedVIN: String {
        didSet { UserDefaults.standard.set(savedVIN, forKey: "voltdash.vin") }
    }

    @Published public var blePhase: TeslaBlePhase = .idle
    @Published public var discoveredTeslas: [DiscoveredTeslaPeripheral] = []
    @Published public var bleNearbyDeviceCount: Int = 0
    @Published public var blePeripheralConnected: Bool = false
    @Published public var canPhase: CanSilentPhase = .idle
    @Published public var discoveredCanAdapters: [DiscoveredCanAdapter] = []

    public var expectedBleLocalName: String {
        let clean = savedVIN.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return clean.count == 17 ? TeslaCryptoEngine.bleLocalName(forVIN: clean) : ""
    }

    @Published public var activeMapRoute: MKRoute?
    @Published public var resolvedDestinationCoordinate: CLLocationCoordinate2D?
    @Published public var nextTurnCue: NextTurnCue?
    @Published public var routeStatusMessage: String?
    @Published public var isMapFollowingVehicle: Bool = true

    @Published public var showConnectionSheet: Bool = false
    @Published public var showSecurityAuditSheet: Bool = false

    /// Synchronized 1.4 Hz (360ms half-period) automotive blinker clock for crisp turn-signal pulsing.
    @Published public var blinkerClockOn: Bool = true
    private var blinkerTask: Task<Void, Never>?

    public init() {
        self.savedVIN = UserDefaults.standard.string(forKey: "voltdash.vin") ?? ""
        self.bleManager = TeslaBleReadOnlyManager(firewall: firewall)
        self.canManager = CanBusSilentBleManager(firewall: firewall)
        wireCallbacks()
    }

    public func bootstrap() {
        startBlinkerClock()
        if isSimulatorActive {
            simulator.start()
        } else {
            locationProvider.requestAndStart()
        }
    }

    private func startBlinkerClock() {
        blinkerTask?.cancel()
        blinkerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(360))
                guard let self else { return }
                self.blinkerClockOn.toggle()
            }
        }
    }

    private func wireCallbacks() {
        bleManager.onPhaseChange = { [weak self] phase in
            guard let self else { return }
            self.blePhase = phase
            let connected = (phase == .streaming)
            if connected && self.isSimulatorActive {
                self.setSimulatorEnabled(false)
            }
            self.snapshot = self.fusion.setConnectionState(bleConnected: connected)
        }

        bleManager.onDiscoveredChange = { [weak self] items in
            self?.discoveredTeslas = items
        }

        bleManager.onScanStatsChange = { [weak self] totalNearby, _ in
            self?.bleNearbyDeviceCount = totalNearby
        }

        bleManager.onConnectionPresenceChange = { [weak self] present in
            self?.blePeripheralConnected = present
        }

        bleManager.onVehicleDataPatch = { [weak self] patch, hz in
            guard let self, !self.isSimulatorActive else { return }
            _ = self.fusion.setConnectionState(bleConnected: true, bleHz: hz)
            self.snapshot = self.fusion.ingestBleVehicleData(patch)
            self.syncRouteIfNeeded()
        }

        bleManager.onVCSECStatus = { [weak self] status in
            guard let self, !self.isSimulatorActive else { return }
            self.snapshot = self.fusion.ingestVCSECStatus(status)
        }

        canManager.onPhaseChange = { [weak self] phase in
            guard let self else { return }
            self.canPhase = phase
            let connected: Bool
            if case .listening = phase { connected = true } else { connected = false }
            if connected && self.isSimulatorActive {
                self.setSimulatorEnabled(false)
            }
            self.snapshot = self.fusion.setConnectionState(canConnected: connected)
        }

        canManager.onDiscoveredChange = { [weak self] items in
            self?.discoveredCanAdapters = items
        }

        canManager.onCanPatch = { [weak self] patch, hz in
            guard let self, !self.isSimulatorActive else { return }
            _ = self.fusion.setConnectionState(canConnected: true, canHz: hz)
            self.snapshot = self.fusion.ingestCanPatch(patch)
        }

        locationProvider.onLocationUpdate = { [weak self] lat, lon, heading in
            guard let self, !self.isSimulatorActive else { return }
            self.snapshot = self.fusion.ingestPhoneLocation(latitude: lat, longitude: lon, headingDeg: heading)
            self.syncRouteIfNeeded()
        }

        locationProvider.onRouteUpdated = { [weak self] route, resolvedDest, cue, statusMsg in
            guard let self else { return }
            self.activeMapRoute = route
            self.resolvedDestinationCoordinate = resolvedDest
            self.nextTurnCue = cue
            self.routeStatusMessage = statusMsg
        }

        simulator.onSnapshot = { [weak self] sim in
            guard let self, self.isSimulatorActive else { return }
            self.snapshot = self.fusion.replaceWithSimulatorSnapshot(sim)
            self.syncRouteIfNeeded()
        }
    }

    public func setSimulatorEnabled(_ enabled: Bool) {
        let changed = (isSimulatorActive != enabled)
        isSimulatorActive = enabled
        if enabled {
            locationProvider.clearRoute()
            simulator.start()
        } else {
            simulator.stop()
            if changed {
                locationProvider.clearRoute()
                snapshot = fusion.resetForLiveVehicle(
                    bleConnected: blePhase == .streaming,
                    canConnected: { if case .listening = canPhase { return true } else { return false } }()
                )
            }
            locationProvider.requestAndStart()
        }
    }

    public func selectScenario(_ scenario: DrivingScenario) {
        activeScenario = scenario
        if !isSimulatorActive {
            setSimulatorEnabled(true)
        }
        simulator.setScenario(scenario)
    }

    public func syncRouteIfNeeded(force: Bool = false) {
        let nav = snapshot.navigation
        guard nav.isActive else {
            if activeMapRoute != nil || resolvedDestinationCoordinate != nil {
                locationProvider.clearRoute()
            }
            return
        }
        // Never request a route until we have a real valid vehicle or phone GPS coordinate.
        guard snapshot.location.isValid else { return }

        let origin = CLLocationCoordinate2D(latitude: snapshot.location.latitude, longitude: snapshot.location.longitude)
        let destCoord: CLLocationCoordinate2D? = {
            if let lat = nav.destinationLatitude, let lon = nav.destinationLongitude,
               abs(lat) > 0.001 || abs(lon) > 0.001 {
                return CLLocationCoordinate2D(latitude: lat, longitude: lon)
            }
            return nil
        }()

        locationProvider.syncRoute(
            from: origin,
            destinationCoordinate: destCoord,
            destinationName: nav.destinationName,
            force: force
        )
    }
}
