import Foundation
import CoreBluetooth
import CryptoKit
import VoltDashCore

public struct DiscoveredTeslaPeripheral: Identifiable, Equatable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let matchesVIN: Bool
}

public enum TeslaBlePhase: Equatable {
    case idle
    case scanning
    case connecting
    case awaitingNFCTap
    case handshaking
    case streaming
    case error(String)

    public var label: String {
        switch self {
        case .idle: return "未连接"
        case .scanning: return "扫描附近车辆…"
        case .connecting: return "建立 BLE 加密连接…"
        case .awaitingNFCTap: return "请将实体 NFC 钥匙卡轻触杯架后方并确认（只读权限）"
        case .handshaking: return "验证只读会话密钥…"
        case .streaming: return "BLE 只读同步中"
        case .error(let msg): return msg
        }
    }
}

/// CoreBluetooth strict read-only Tesla BLE client (`ROLE_VEHICLE_MONITOR = 5`).
/// Implements Tesla GATT `00000211-b2d1-43f0-9b88-960cebf8b91e`, 2-byte big-endian framing,
/// 2026+ Zlib compressed `GetVehicleData` streaming, passive VCSEC status broadcasts, and
/// 20-second passive Version characteristic keepalive.
@MainActor
public final class TeslaBleReadOnlyManager: NSObject {
    nonisolated public static let serviceUUID = CBUUID(string: "00000211-b2d1-43f0-9b88-960cebf8b91e")
    nonisolated public static let txCharUUID = CBUUID(string: "00000212-b2d1-43f0-9b88-960cebf8b91e")
    nonisolated public static let rxCharUUID = CBUUID(string: "00000213-b2d1-43f0-9b88-960cebf8b91e")
    nonisolated public static let versionCharUUID = CBUUID(string: "00000214-b2d1-43f0-9b88-960cebf8b91e")

    public let firewall: ReadOnlyFirewall
    private let keyStore: KeychainKeyStore
    private let frameDecoder = TeslaBleFrameDecoder()

    private var central: CBCentralManager?
    private var pendingScanAfterPowerOn = false
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var txChar: CBCharacteristic?
    private var rxChar: CBCharacteristic?
    private var versionChar: CBCharacteristic?

    private var targetVIN: String = ""
    private var expectedLocalName: String = ""
    private var routingAddress16 = TeslaCryptoEngine.randomBytes(count: 16)
    private var privateKey: P256.KeyAgreement.PrivateKey?

    private var vcsecSession: TeslaReadOnlySession?
    private var infotainmentSession: TeslaReadOnlySession?
    private var pendingHandshakeChallenge: [TeslaDomain: Data] = [:]
    private var pendingRequestHashes: [Data: Data] = [:] // uuid -> requestHash

    private var pollTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var packetCounterWindow: [Date] = []
    private var pollTick: Int = 0

    // Callbacks into DashboardCoordinator
    public var onPhaseChange: ((TeslaBlePhase) -> Void)?
    public var onDiscoveredChange: (([DiscoveredTeslaPeripheral]) -> Void)?
    public var onVehicleDataPatch: ((DecodedVehicleDataPatch, Double) -> Void)?
    public var onVCSECStatus: ((DecodedVCSECStatus) -> Void)?

    private var discoveredItems: [DiscoveredTeslaPeripheral] = []

    public init(firewall: ReadOnlyFirewall, keyStore: KeychainKeyStore = KeychainKeyStore()) {
        self.firewall = firewall
        self.keyStore = keyStore
        super.init()
        self.privateKey = try? keyStore.loadOrCreatePrivateKey()
    }

    private func ensureCentral() -> CBCentralManager {
        if let central { return central }
        let mgr = CBCentralManager(delegate: self, queue: .main)
        self.central = mgr
        return mgr
    }

    public var publicKeyFingerprintHex: String {
        guard let key = privateKey else { return "--" }
        let pub = TeslaCryptoEngine.uncompressedPublicKey65(from: key)
        return pub.prefix(6).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    // MARK: - Scan & Connect

    public func startScanning(vin: String) {
        targetVIN = vin.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        expectedLocalName = targetVIN.count == 17 ? TeslaCryptoEngine.bleLocalName(forVIN: targetVIN) : ""
        discoveredItems.removeAll()
        discoveredPeripherals.removeAll()
        onDiscoveredChange?([])

        let mgr = ensureCentral()
        switch mgr.state {
        case .poweredOn:
            pendingScanAfterPowerOn = false
            onPhaseChange?(.scanning)
            mgr.scanForPeripherals(
                withServices: [Self.serviceUUID],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
        case .unknown, .resetting:
            pendingScanAfterPowerOn = true
            onPhaseChange?(.scanning)
        case .unauthorized:
            pendingScanAfterPowerOn = false
            onPhaseChange?(.error("请在系统设置中允许 VoltDash 使用蓝牙"))
        default:
            pendingScanAfterPowerOn = false
            onPhaseChange?(.error("请先在系统设置中开启蓝牙"))
        }
    }

    public func stopScanning() {
        pendingScanAfterPowerOn = false
        central?.stopScan()
    }

    public func connect(peripheralID: UUID, vin: String) {
        targetVIN = vin.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let peripheral = discoveredPeripherals[peripheralID] else {
            onPhaseChange?(.error("未找到目标车辆蓝牙设备"))
            return
        }
        stopScanning()
        disconnect()
        activePeripheral = peripheral
        peripheral.delegate = self
        onPhaseChange?(.connecting)
        ensureCentral().connect(peripheral, options: nil)
    }

    public func disconnect() {
        pollTask?.cancel()
        pollTask = nil
        keepaliveTask?.cancel()
        keepaliveTask = nil
        vcsecSession = nil
        infotainmentSession = nil
        pendingHandshakeChallenge.removeAll()
        pendingRequestHashes.removeAll()
        frameDecoder.reset()
        if let p = activePeripheral {
            central?.cancelPeripheralConnection(p)
        }
        activePeripheral = nil
        txChar = nil
        rxChar = nil
        versionChar = nil
        onPhaseChange?(.idle)
    }

    // MARK: - Read-Only Virtual Key Enrollment (ROLE_VEHICLE_MONITOR = 5)

    /// Sends a one-time NFC-card pairing request strictly locked to `ROLE_VEHICLE_MONITOR (5)`.
    /// Even if compromised, the vehicle itself rejects any control command signed by this key.
    public func sendReadOnlyKeyPairingRequest() {
        guard let key = privateKey else {
            onPhaseChange?(.error("密钥初始化失败"))
            return
        }
        let pub65 = TeslaCryptoEngine.uncompressedPublicKey65(from: key)
        let toVCSEC = TeslaReadOnlyEncoder.encodeReadOnlyKeyPairingRequest(publicKeyUncompressed65: pub65)

        do {
            try firewall.validateTeslaOutbound(domain: .vehicleSecurity, payloadKind: .vcsecUnsignedMessage(toVCSEC))
            let uuid16 = TeslaCryptoEngine.randomBytes(count: 16)
            let wire = TeslaReadOnlyEncoder.encodeUnsignedVCSECRoutableMessage(
                routingAddress16: routingAddress16,
                toVCSECBytes: toVCSEC,
                uuid16: uuid16
            )
            writeFramed(wire)
            onPhaseChange?(.awaitingNFCTap)
        } catch {
            onPhaseChange?(.error(error.localizedDescription))
        }
    }

    /// Triggers Infotainment + VCSEC read-only session handshakes after pairing or reconnect.
    public func startReadOnlySessionHandshake() {
        onPhaseChange?(.handshaking)
        sendSessionInfoRequest(domain: .infotainment)
        sendSessionInfoRequest(domain: .vehicleSecurity)
    }

    // MARK: - Private Protocol Loop

    private func sendSessionInfoRequest(domain: TeslaDomain) {
        guard let key = privateKey else { return }
        do {
            try firewall.validateTeslaOutbound(domain: domain, payloadKind: .sessionInfoRequest)
            let challenge = TeslaCryptoEngine.randomBytes(count: 16)
            pendingHandshakeChallenge[domain] = challenge
            let wire = TeslaReadOnlyEncoder.encodeSessionInfoRequest(
                domain: domain,
                clientPublicKey65: TeslaCryptoEngine.uncompressedPublicKey65(from: key),
                challenge16: challenge,
                routingAddress16: routingAddress16,
                uuid16: TeslaCryptoEngine.randomBytes(count: 16)
            )
            writeFramed(wire)
        } catch {
            onPhaseChange?(.error(error.localizedDescription))
        }
    }

    private func startTelemetryPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollNextCategory()
                // ~3 Hz high-priority DriveState cadence (median ~300 ms, gentle on BLE link & battery)
                try? await Task.sleep(for: .milliseconds(320))
            }
        }

        // Passive Version characteristic read every 20s prevents idle 42s BLE link drops without mutating state.
        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self, let p = self.activePeripheral, let vChar = self.versionChar else { continue }
                p.readValue(for: vChar)
            }
        }
    }

    private func pollNextCategory() async {
        guard let session = infotainmentSession else { return }
        pollTick &+= 1

        // Request 1 category per frame to stay under BLE MTU (~350B compressed).
        // Schedule: DriveState ~75% of ticks (~2.4–3Hz), interleaving Location, Charge, Tires, Closures, Climate, Media.
        let category: VehicleDataCategory
        switch pollTick % 12 {
        case 3: category = .locationState
        case 6: category = .chargeState
        case 9: category = .closuresState
        case 11:
            switch (pollTick / 12) % 3 {
            case 0: category = .tirePressureState
            case 1: category = .climateState
            default: category = .mediaState
            }
        default:
            category = .driveState
        }

        do {
            let actionBytes = TeslaReadOnlyEncoder.encodeGetVehicleData(category)
            let packet = try session.encryptReadOnlyRequest(payloadKind: .carServerAction(actionBytes))
            pendingRequestHashes[packet.uuid] = packet.requestHash
            if pendingRequestHashes.count > 32 {
                pendingRequestHashes.removeAll(keepingCapacity: true)
            }
            writeFramed(packet.routableMessageBytes)
        } catch {
            onPhaseChange?(.error(error.localizedDescription))
        }
    }

    private func writeFramed(_ routableBytes: Data) {
        guard let peripheral = activePeripheral, let tx = txChar else { return }
        let mtu = max(20, peripheral.maximumWriteValueLength(for: .withResponse))
        let chunks = TeslaBleFrameDecoder.encodeFramed(routableBytes, maxChunkSize: mtu)
        for chunk in chunks {
            peripheral.writeValue(chunk, for: tx, type: .withResponse)
        }
    }

    private func handleCompleteFrame(_ frameData: Data) {
        guard let envelope = try? TeslaReadOnlyDecoder.decodeRoutableMessage(frameData) else {
            return
        }

        // 1. Handle SessionInfo handshake reply
        if let infoBytes = envelope.sessionInfoBytes,
           let hmacTag = envelope.sessionInfoHmacTag,
           let key = privateKey,
           let challenge = pendingHandshakeChallenge[envelope.fromDomain] {
            do {
                let session = try TeslaReadOnlySession.fromAuthenticatedHandshake(
                    domain: envelope.fromDomain,
                    vin: targetVIN,
                    routingAddress16: routingAddress16,
                    localPrivateKey: key,
                    challenge: challenge,
                    encodedSessionInfo: infoBytes,
                    hmacTag: hmacTag,
                    firewall: firewall
                )
                if envelope.fromDomain == .infotainment {
                    infotainmentSession = session
                    onPhaseChange?(.streaming)
                    startTelemetryPolling()
                } else if envelope.fromDomain == .vehicleSecurity {
                    vcsecSession = session
                }
            } catch TeslaCryptoError.keyNotEnrolled {
                onPhaseChange?(.awaitingNFCTap)
            } catch {
                onPhaseChange?(.error("会话验签失败: \(error.localizedDescription)"))
            }
            return
        }

        // 2. Resync session on epoch/counter/time fault if SessionInfo piggybacked
        if envelope.signedMessageFault == .incorrectEpoch ||
            envelope.signedMessageFault == .invalidTokenOrCounter ||
            envelope.signedMessageFault == .timeExpired {
            sendSessionInfoRequest(domain: envelope.fromDomain)
            return
        }

        // 3. Decrypt + optional RFC1950 zlib inflate for Infotainment VehicleData replies
        if envelope.fromDomain == .infotainment, let session = infotainmentSession {
            let reqHash = envelope.requestUUID.flatMap { pendingRequestHashes.removeValue(forKey: $0) } ?? Data()
            guard let plaintext = try? session.decryptAndInflateResponse(envelope, requestHash: reqHash),
                  !plaintext.isEmpty,
                  let patch = try? TeslaReadOnlyDecoder.decodeCarServerResponse(plaintext) else {
                return
            }
            let now = Date()
            packetCounterWindow.append(now)
            packetCounterWindow.removeAll { now.timeIntervalSince($0) > 3.0 }
            let hz = Double(packetCounterWindow.count) / 3.0
            onVehicleDataPatch?(patch, hz)
            return
        }

        // 4. Passive unsolicited VCSEC VehicleStatus / Whitelist pairing status notifications
        if envelope.fromDomain == .vehicleSecurity, let payload = envelope.protobufPayload {
            let plainPayload: Data
            if envelope.hasEncryptedResponse, let session = vcsecSession,
               let reqHash = envelope.requestUUID.flatMap({ pendingRequestHashes.removeValue(forKey: $0) }),
               let decrypted = try? session.decryptAndInflateResponse(envelope, requestHash: reqHash) {
                plainPayload = decrypted
            } else {
                plainPayload = payload
            }

            if let vcsec = try? TeslaReadOnlyDecoder.decodeFromVCSECMessage(plainPayload) {
                onVCSECStatus?(vcsec)
                // Whitelist add succeeded (operationStatus == 0): auto-start read-only handshake
                if vcsec.whitelistOperationStatus == 0 {
                    startReadOnlySessionHandshake()
                }
            }
        }
    }
}

// MARK: - CBCentralManagerDelegate & CBPeripheralDelegate

extension TeslaBleReadOnlyManager: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor in
            if state == .poweredOn, pendingScanAfterPowerOn {
                pendingScanAfterPowerOn = false
                onPhaseChange?(.scanning)
                central.scanForPeripherals(
                    withServices: [Self.serviceUUID],
                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
                )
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
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "Tesla BLE"
        let rssiVal = RSSI.intValue
        Task { @MainActor in
            discoveredPeripherals[peripheral.identifier] = peripheral
            let matched = !expectedLocalName.isEmpty && localName.caseInsensitiveCompare(expectedLocalName) == .orderedSame
            let item = DiscoveredTeslaPeripheral(
                id: peripheral.identifier,
                name: localName,
                rssi: rssiVal,
                matchesVIN: matched
            )
            if let idx = discoveredItems.firstIndex(where: { $0.id == item.id }) {
                discoveredItems[idx] = item
            } else {
                discoveredItems.append(item)
            }
            discoveredItems.sort { ($0.matchesVIN ? 1 : 0, $0.rssi) > ($1.matchesVIN ? 1 : 0, $1.rssi) }
            onDiscoveredChange?(discoveredItems)
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            peripheral.discoverServices([Self.serviceUUID])
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            onPhaseChange?(.error("BLE 连接失败: \(error?.localizedDescription ?? "未知错误")"))
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            pollTask?.cancel()
            keepaliveTask?.cancel()
            onPhaseChange?(.idle)
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else { return }
            peripheral.discoverCharacteristics([Self.txCharUUID, Self.rxCharUUID, Self.versionCharUUID], for: service)
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            for char in service.characteristics ?? [] {
                switch char.uuid {
                case Self.txCharUUID: txChar = char
                case Self.rxCharUUID:
                    rxChar = char
                    peripheral.setNotifyValue(true, for: char)
                case Self.versionCharUUID: versionChar = char
                default: break
                }
            }
            if txChar != nil && rxChar != nil {
                startReadOnlySessionHandshake()
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.rxCharUUID, let chunk = characteristic.value else { return }
        let frames = frameDecoder.append(chunk: chunk)
        Task { @MainActor in
            for frame in frames {
                handleCompleteFrame(frame)
            }
        }
    }
}
