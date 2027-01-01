import Foundation
import CoreBluetooth
import VoltDashCore

public struct DiscoveredCanAdapter: Identifiable, Equatable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let supportsSTN: Bool
}

public enum CanSilentPhase: Equatable {
    case idle
    case scanning
    case configuringSilentMode
    case listening(hz: Double)
    case error(String)

    public var label: String {
        switch self {
        case .idle: return "未连接 CAN 模块"
        case .scanning: return "搜索只读 CAN/OBD 蓝牙…"
        case .configuringSilentMode: return "启用 ATCSM0 硬件只听模式…"
        case .listening(let hz): return String(format: "CAN 静默监听 %.0f Hz", hz)
        case .error(let msg): return msg
        }
    }
}

/// CoreBluetooth Passive Listen-Only CAN/OBD-II Adapter Manager.
/// Supports OBDLink CX / MX+, vLinker MC+, Veepeak BLE+, and ELM327 BLE adapters.
///
/// Safety Architecture:
/// - Forces hardware **CAN Silent Monitoring (`ATCSM0`)** so the transceiver NEVER drives CAN-H/CAN-L.
/// - Every command sent to the dongle is verified by `ReadOnlyFirewall.validateCanAdapterCommand`.
/// - Streams real-time turn signals (`0x3F5`), headlights, blind-spot & Autopilot (`0x399`),
///   speed (`0x257`), gear & brake (`0x118`), HV power (`0x132`), and SoC (`0x292`).
@MainActor
public final class CanBusSilentBleManager: NSObject {
    // Common BLE GATT service UUIDs for OBDLink CX, vLinker MC+, Veepeak BLE+, ELM327 BLE
    nonisolated public static let knownServiceUUIDs: [CBUUID] = [
        CBUUID(string: "FFF0"),
        CBUUID(string: "FFE0"),
        CBUUID(string: "18F0"),
        CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2")
    ]

    public let firewall: ReadOnlyFirewall
    private let parser = Elm327SilentParser()
    private var central: CBCentralManager?
    private var pendingScanAfterPowerOn = false
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var discovered: [DiscoveredCanAdapter] = []

    private var activePeripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var useSTNFilters = false
    private var frameTimestamps: [Date] = []

    public var onPhaseChange: ((CanSilentPhase) -> Void)?
    public var onDiscoveredChange: (([DiscoveredCanAdapter]) -> Void)?
    public var onCanPatch: ((DecodedCanPatch, Double) -> Void)?

    public init(firewall: ReadOnlyFirewall) {
        self.firewall = firewall
        super.init()
    }

    private func ensureCentral() -> CBCentralManager {
        if let central { return central }
        let mgr = CBCentralManager(delegate: self, queue: .main)
        self.central = mgr
        return mgr
    }

    public func startScanning() {
        discovered.removeAll()
        peripherals.removeAll()
        onDiscoveredChange?([])

        let mgr = ensureCentral()
        switch mgr.state {
        case .poweredOn:
            pendingScanAfterPowerOn = false
            onPhaseChange?(.scanning)
            mgr.scanForPeripherals(withServices: Self.knownServiceUUIDs, options: nil)
        case .unknown, .resetting:
            pendingScanAfterPowerOn = true
            onPhaseChange?(.scanning)
        case .unauthorized:
            pendingScanAfterPowerOn = false
            onPhaseChange?(.error("请在系统设置中允许 VoltDash 使用蓝牙"))
        default:
            pendingScanAfterPowerOn = false
            onPhaseChange?(.error("请开启蓝牙"))
        }
    }

    public func stopScanning() {
        pendingScanAfterPowerOn = false
        central?.stopScan()
    }

    public func connect(adapterID: UUID) {
        guard let peripheral = peripherals[adapterID] else { return }
        useSTNFilters = discovered.first(where: { $0.id == adapterID })?.supportsSTN ?? false
        stopScanning()
        disconnect()
        activePeripheral = peripheral
        peripheral.delegate = self
        onPhaseChange?(.configuringSilentMode)
        ensureCentral().connect(peripheral, options: nil)
    }

    public func disconnect() {
        parser.reset()
        if let p = activePeripheral {
            central?.cancelPeripheralConnection(p)
        }
        activePeripheral = nil
        writeChar = nil
        notifyChar = nil
        onPhaseChange?(.idle)
    }

    /// Runs the firewall-enforced passive silent monitor setup (`ATCSM0` + `STMA`/`ATMA`).
    private func initializeSilentListenOnlyMode() {
        Task { [weak self] in
            guard let self else { return }
            let commands = Elm327SilentParser.standardSilentInitCommands +
                (self.useSTNFilters ? Elm327SilentParser.stnPassFilterCommands : [Elm327SilentParser.genericElmMonitorCommand])

            for cmd in commands {
                do {
                    let validatedData = try self.firewall.validateCanAdapterCommand(cmd)
                    self.writeValidatedBytes(validatedData)
                    try? await Task.sleep(for: .milliseconds(cmd == "ATZ" ? 450 : 90))
                } catch {
                    self.onPhaseChange?(.error(error.localizedDescription))
                    return
                }
            }
            self.onPhaseChange?(.listening(hz: 0))
        }
    }

    private func writeValidatedBytes(_ bytes: Data) {
        guard let peripheral = activePeripheral, let char = writeChar else { return }
        let writeType: CBCharacteristicWriteType = char.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(bytes, for: char, type: writeType)
    }
}

extension CanBusSilentBleManager: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor in
            if state == .poweredOn, pendingScanAfterPowerOn {
                pendingScanAfterPowerOn = false
                onPhaseChange?(.scanning)
                central.scanForPeripherals(withServices: Self.knownServiceUUIDs, options: nil)
            } else if state == .unauthorized {
                pendingScanAfterPowerOn = false
                onPhaseChange?(.error("请在系统设置中允许 VoltDash 使用蓝牙"))
            } else if state != .poweredOn && state != .unknown && state != .resetting {
                pendingScanAfterPowerOn = false
                onPhaseChange?(.idle)
            }
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "OBD-II BLE"
        let lower = name.lowercased()
        let isSTN = lower.contains("obdlink") || lower.contains("vlinker") || lower.contains("stn")
        let rssiVal = RSSI.intValue

        Task { @MainActor in
            peripherals[peripheral.identifier] = peripheral
            let item = DiscoveredCanAdapter(id: peripheral.identifier, name: name, rssi: rssiVal, supportsSTN: isSTN)
            if let idx = discovered.firstIndex(where: { $0.id == item.id }) {
                discovered[idx] = item
            } else {
                discovered.append(item)
            }
            discovered.sort { $0.rssi > $1.rssi }
            onDiscoveredChange?(discovered)
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            peripheral.discoverServices(Self.knownServiceUUIDs)
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            onPhaseChange?(.idle)
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            for service in peripheral.services ?? [] {
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            for char in service.characteristics ?? [] {
                if char.properties.contains(.notify) || char.properties.contains(.indicate) {
                    notifyChar = char
                    peripheral.setNotifyValue(true, for: char)
                }
                if char.properties.contains(.write) || char.properties.contains(.writeWithoutResponse) {
                    writeChar = char
                }
            }
            if writeChar != nil && notifyChar != nil {
                initializeSilentListenOnlyMode()
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        let frames = parser.ingest(chunk: data)
        guard !frames.isEmpty else { return }

        Task { @MainActor in
            let now = Date()
            for frame in frames {
                if let patch = TeslaCanDbcDecoder.decode(frame) {
                    frameTimestamps.append(now)
                    frameTimestamps.removeAll { now.timeIntervalSince($0) > 1.0 }
                    let hz = Double(frameTimestamps.count)
                    onCanPatch?(patch, hz)
                    onPhaseChange?(.listening(hz: hz))
                }
            }
        }
    }
}
