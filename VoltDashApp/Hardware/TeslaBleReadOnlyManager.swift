import Foundation
import CoreBluetooth
import CryptoKit
import VoltDashCore

public struct DiscoveredTeslaPeripheral: Identifiable, Equatable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let matchesVIN: Bool
    public let alreadySystemConnected: Bool
}

public enum TeslaBlePhase: Equatable {
    case idle
    case scanning
    case connecting
    case connectedNeedsPairing
    case awaitingNFCTap
    case handshaking
    case streaming
    case error(String)

    public var label: String {
        switch self {
        case .idle: return "未连接"
        case .scanning: return "正在扫描附近 Tesla 蓝牙…"
        case .connecting: return "正在建立 BLE 连接与订阅…"
        case .connectedNeedsPairing: return "已连上车辆，尚未注册只读钥匙 — 请点击「发送只读配对」"
        case .awaitingNFCTap: return "已发送只读配对！请将实体 NFC 钥匙卡轻触杯架后方并在中控屏确认"
        case .handshaking: return "正在验证只读会话密钥…"
        case .streaming: return "BLE 只读同步中"
        case .error(let msg): return msg
        }
    }
}

/// CoreBluetooth strict read-only Tesla BLE client (`ROLE_VEHICLE_MONITOR = 5`).
///
/// Key real-world Tesla iOS BLE behaviors implemented here:
/// 1. **Unfiltered scan + `retrieveConnectedPeripherals`**: Tesla vehicles do NOT advertise the 128-bit
///    `00000211-...` service UUID in primary ADV packets (they advertise `S<16-hex>C` local name / 0x1122).
///    Additionally, if the official Tesla Phone Key app already holds a BLE link, iOS hides it from scans
///    unless retrieved via `retrieveConnectedPeripherals(withServices: [serviceUUID])`.
/// 2. **CCCD notification gate**: waits for `didUpdateNotificationStateFor` before sending `SessionInfoRequest`.
/// 3. **Serialized ATT-MTU chunked writes**: uses real negotiated `.withoutResponse` MTU capped safely and
///    waits for `didWriteValueFor` per chunk so Tesla VCSEC never drops frames or rejects Long Writes.
/// 4. **Raw `ToVCSECMessage` NFC pairing**: matches `teslamotors/vehicle-command/pkg/vehicle/security.go`
///    hardcoded strictly to `ROLE_VEHICLE_MONITOR (5)` with automatic 3-second whitelist verification polling.
@MainActor
public final class TeslaBleReadOnlyManager: NSObject {
    nonisolated public static let serviceUUID = CBUUID(string: "00000211-b2d1-43f0-9b88-960cebf8b91e")
    nonisolated public static let advService16UUID = CBUUID(string: "1122")
    nonisolated public static let txCharUUID = CBUUID(string: "00000212-b2d1-43f0-9b88-960cebf8b91e")
    nonisolated public static let rxCharUUID = CBUUID(string: "00000213-b2d1-43f0-9b88-960cebf8b91e")
    nonisolated public static let versionCharUUID = CBUUID(string: "00000214-b2d1-43f0-9b88-960cebf8b91e")

    public let firewall: ReadOnlyFirewall
    private let keyStore: KeychainKeyStore
    private let frameDecoder = TeslaBleFrameDecoder()

    private var central: CBCentralManager?
    private var pendingScanAfterPowerOn = false
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var seenAnyBleIDs: Set<UUID> = []
    private var activePeripheral: CBPeripheral?
    private var txChar: CBCharacteristic?
    private var rxChar: CBCharacteristic?
    private var versionChar: CBCharacteristic?

    // Serialized GATT write queue
    private var writeChunkQueue: [Data] = []
    private var isWritingChunk = false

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
    private var handshakeTimeoutTask: Task<Void, Never>?
    private var enrollVerifyTask: Task<Void, Never>?
    private var packetCounterWindow: [Date] = []
    private var pollTick: Int = 0

    // Callbacks into DashboardCoordinator
    public var onPhaseChange: ((TeslaBlePhase) -> Void)?
    public var onDiscoveredChange: (([DiscoveredTeslaPeripheral]) -> Void)?
    public var onScanStatsChange: ((Int, Int) -> Void)? // (totalNearbyBleDevices, matchedTeslas)
    public var onConnectionPresenceChange: ((Bool) -> Void)?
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

    public var isPeripheralReady: Bool {
        activePeripheral?.state == .connected && txChar != nil && rxChar != nil
    }

    // MARK: - Scan & Connect

    public func startScanning(vin: String) {
        targetVIN = vin.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        expectedLocalName = targetVIN.count == 17 ? TeslaCryptoEngine.bleLocalName(forVIN: targetVIN) : ""
        discoveredItems.removeAll()
        discoveredPeripherals.removeAll()
        seenAnyBleIDs.removeAll()
        onDiscoveredChange?([])
        onScanStatsChange?(0, 0)

        let mgr = ensureCentral()
        switch mgr.state {
        case .poweredOn:
            pendingScanAfterPowerOn = false
            beginRealTeslaScan(with: mgr)
        case .unknown, .resetting:
            pendingScanAfterPowerOn = true
            onPhaseChange?(.scanning)
        case .unauthorized:
            pendingScanAfterPowerOn = false
            onPhaseChange?(.error("请在系统设置 → 隐私与安全性 → 蓝牙 中允许 VoltDash"))
        default:
            pendingScanAfterPowerOn = false
            onPhaseChange?(.error("请先在控制中心开启蓝牙"))
        }
    }

    private func beginRealTeslaScan(with mgr: CBCentralManager) {
        onPhaseChange?(.scanning)

        // 1. Immediately pull any Tesla already connected by iOS (e.g. official Tesla Phone Key app)
        let alreadyConnected = mgr.retrieveConnectedPeripherals(withServices: [Self.serviceUUID])
        for p in alreadyConnected {
            let name = p.name ?? (expectedLocalName.isEmpty ? "Tesla (系统已连接)" : expectedLocalName)
            upsertDiscoveredTesla(peripheral: p, name: name, rssi: -45, alreadySystemConnected: true)
        }

        // 2. Unfiltered BLE scan: Tesla broadcasts S<16-hex>C name & 0x1122, NOT the 128-bit 00000211 UUID
        mgr.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    public func stopScanning() {
        pendingScanAfterPowerOn = false
        central?.stopScan()
    }

    public func connect(peripheralID: UUID, vin: String) {
        targetVIN = vin.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        expectedLocalName = targetVIN.count == 17 ? TeslaCryptoEngine.bleLocalName(forVIN: targetVIN) : ""

        guard let peripheral = discoveredPeripherals[peripheralID] else {
            onPhaseChange?(.error("未找到目标车辆蓝牙设备，请重新扫描"))
            return
        }
        stopScanning()
        disconnect(resetPhase: false)
        activePeripheral = peripheral
        peripheral.delegate = self
        onPhaseChange?(.connecting)
        ensureCentral().connect(peripheral, options: nil)
    }

    public func disconnect(resetPhase: Bool = true) {
        pollTask?.cancel()
        pollTask = nil
        keepaliveTask?.cancel()
        keepaliveTask = nil
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        enrollVerifyTask?.cancel()
        enrollVerifyTask = nil
        vcsecSession = nil
        infotainmentSession = nil
        pendingHandshakeChallenge.removeAll()
        pendingRequestHashes.removeAll()
        writeChunkQueue.removeAll()
        isWritingChunk = false
        frameDecoder.reset()
        if let p = activePeripheral {
            central?.cancelPeripheralConnection(p)
        }
        activePeripheral = nil
        txChar = nil
        rxChar = nil
        versionChar = nil
        onConnectionPresenceChange?(false)
        if resetPhase {
            onPhaseChange?(.idle)
        }
    }

    // MARK: - Read-Only Virtual Key Enrollment (ROLE_VEHICLE_MONITOR = 5)

    /// Sends raw `ToVCSECMessage` add-key request strictly hardcoded to `ROLE_VEHICLE_MONITOR (5)`
    /// per official `teslamotors/vehicle-command/pkg/vehicle/security.go` (`SendAddKeyRequestWithRole`).
    public func sendReadOnlyKeyPairingRequest() {
        guard isPeripheralReady else {
            onPhaseChange?(.error("请先点击列表中车辆的「连接」按钮"))
            return
        }
        guard let key = privateKey else {
            onPhaseChange?(.error("密钥初始化失败"))
            return
        }
        let pub65 = TeslaCryptoEngine.uncompressedPublicKey65(from: key)
        let toVCSEC = TeslaReadOnlyEncoder.encodeReadOnlyKeyPairingRequest(publicKeyUncompressed65: pub65)

        do {
            // Layer 3 ReadOnlyFirewall verifies keyRole == ROLE_VEHICLE_MONITOR (5) before transmit
            try firewall.validateTeslaOutbound(domain: .vehicleSecurity, payloadKind: .vcsecUnsignedMessage(toVCSEC))
            handshakeTimeoutTask?.cancel()
            writeFramed(toVCSEC)
            onPhaseChange?(.awaitingNFCTap)
            startEnrollmentVerificationPolling()
        } catch {
            onPhaseChange?(.error(error.localizedDescription))
        }
    }

    /// Triggers Infotainment + VCSEC read-only session handshakes after pairing or reconnect.
    public func startReadOnlySessionHandshake() {
        guard isPeripheralReady else { return }
        onPhaseChange?(.handshaking)
        sendSessionInfoRequest(domain: .vehicleSecurity)
        sendSessionInfoRequest(domain: .infotainment)

        // If the key is not yet enrolled, some firmware versions stay silent or only reply on VCSEC;
        // after 4s without Infotainment session, prompt user cleanly to pair via NFC card.
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.infotainmentSession == nil, self.isPeripheralReady else { return }
            self.onPhaseChange?(.connectedNeedsPairing)
        }
    }

    private func startEnrollmentVerificationPolling() {
        enrollVerifyTask?.cancel()
        enrollVerifyTask = Task { [weak self] in
            for _ in 0..<40 { // Poll up to 2 minutes while user taps NFC card & confirms on screen
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, self.isPeripheralReady, self.infotainmentSession == nil else {
                    return
                }
                self.sendSessionInfoRequest(domain: .infotainment)
                self.sendSessionInfoRequest(domain: .vehicleSecurity)
            }
        }
    }

    // MARK: - Private Protocol Loop

    private func sendSessionInfoRequest(domain: TeslaDomain) {
        guard let key = privateKey else { return }
        do {
            try firewall.validateTeslaOutbound(domain: domain, payloadKind: .sessionInfoRequest)
            let challengeUuid = TeslaCryptoEngine.randomBytes(count: 16)
            pendingHandshakeChallenge[domain] = challengeUuid
            let wire = TeslaReadOnlyEncoder.encodeSessionInfoRequest(
                domain: domain,
                clientPublicKey65: TeslaCryptoEngine.uncompressedPublicKey65(from: key),
                challenge16: challengeUuid,
                routingAddress16: routingAddress16
            )
            writeFramed(wire)
        } catch {
            onPhaseChange?(.error(error.localizedDescription))
        }
    }

    private func startTelemetryPolling() {
        handshakeTimeoutTask?.cancel()
        enrollVerifyTask?.cancel()
        pollTask?.cancel()

        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollNextCategory()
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

        let category: VehicleDataCategory
        if pollTick == 1 {
            category = .driveState
        } else if pollTick == 2 {
            category = .locationState
        } else if pollTick == 3 {
            category = .chargeState
        } else {
            switch pollTick % 10 {
            case 2, 7: category = .locationState
            case 5: category = .chargeState
            case 8: category = .closuresState
            case 9:
                switch (pollTick / 10) % 3 {
                case 0: category = .tirePressureState
                case 1: category = .climateState
                default: category = .mediaState
                }
            default:
                category = .driveState
            }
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

    // MARK: - Serialized Chunked GATT Write Queue

    private func writeFramed(_ payload: Data) {
        guard let peripheral = activePeripheral, txChar != nil else { return }
        // Use actual negotiated ATT MTU via .withoutResponse (NOT .withResponse which returns 512 Long Write)
        let negotiatedChunk = min(max(20, peripheral.maximumWriteValueLength(for: .withoutResponse)), 120)
        let chunks = TeslaBleFrameDecoder.encodeFramed(payload, maxChunkSize: negotiatedChunk)
        writeChunkQueue.append(contentsOf: chunks)
        drainWriteQueue()
    }

    private func drainWriteQueue() {
        guard !isWritingChunk,
              let peripheral = activePeripheral,
              let tx = txChar,
              !writeChunkQueue.isEmpty else {
            return
        }
        let next = writeChunkQueue.removeFirst()
        isWritingChunk = true
        peripheral.writeValue(next, for: tx, type: .withResponse)
    }

    // MARK: - Frame Handling

    private func handleCompleteFrame(_ frameData: Data) {
        guard let envelope = try? TeslaReadOnlyDecoder.decodeRoutableMessage(frameData) else {
            // Also check raw FromVCSECMessage (sent directly during NFC whitelist pairing)
            handleRawVCSECPayload(frameData)
            return
        }

        // If frame wasn't a RoutableMessage (no domain, no sessionInfo, no payload), try raw FromVCSECMessage
        if envelope.fromDomain == .broadcast && envelope.sessionInfoBytes == nil && envelope.protobufPayload == nil {
            handleRawVCSECPayload(frameData)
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
                    // Key is enrolled on VCSEC; ensure Infotainment handshake also completes
                    if infotainmentSession == nil {
                        sendSessionInfoRequest(domain: .infotainment)
                    }
                }
            } catch TeslaCryptoError.keyNotEnrolled {
                handshakeTimeoutTask?.cancel()
                onPhaseChange?(.connectedNeedsPairing)
            } catch {
                onPhaseChange?(.error("会话验签失败，请检查 17 位 VIN 码是否填写正确"))
            }
            return
        }

        // 2. Unenrolled key fault
        if envelope.signedMessageFault == .unknownKeyId || envelope.signedMessageFault == .inactiveKey {
            handshakeTimeoutTask?.cancel()
            onPhaseChange?(.connectedNeedsPairing)
            return
        }

        // 3. Resync session on epoch/counter/time fault
        if envelope.signedMessageFault == .incorrectEpoch ||
            envelope.signedMessageFault == .invalidTokenOrCounter ||
            envelope.signedMessageFault == .timeExpired {
            sendSessionInfoRequest(domain: envelope.fromDomain)
            return
        }

        // 4. Decrypt + optional RFC1950 zlib inflate for Infotainment VehicleData replies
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

        // 5. Passive unsolicited VCSEC VehicleStatus / Whitelist pairing status notifications
        if envelope.fromDomain == .vehicleSecurity, let payload = envelope.protobufPayload {
            let plainPayload: Data
            if envelope.hasEncryptedResponse, let session = vcsecSession,
               let reqHash = envelope.requestUUID.flatMap({ pendingRequestHashes.removeValue(forKey: $0) }),
               let decrypted = try? session.decryptAndInflateResponse(envelope, requestHash: reqHash) {
                plainPayload = decrypted
            } else {
                plainPayload = payload
            }
            handleRawVCSECPayload(plainPayload)
        }
    }

    private func handleRawVCSECPayload(_ data: Data) {
        guard let vcsec = try? TeslaReadOnlyDecoder.decodeFromVCSECMessage(data) else { return }
        onVCSECStatus?(vcsec)
        if vcsec.whitelistOperationStatus == 0 {
            startReadOnlySessionHandshake()
        }
    }

    // MARK: - Tesla Beacon Classifier

    nonisolated private static func isTeslaLocalName(_ name: String) -> Bool {
        guard name.count == 18, name.first == "S", name.last == "C" else { return false }
        let hexPart = name.dropFirst().dropLast()
        return hexPart.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) ||
            (scalar.value >= 65 && scalar.value <= 70) ||
            (scalar.value >= 97 && scalar.value <= 102)
        }
    }

    private func upsertDiscoveredTesla(
        peripheral: CBPeripheral,
        name: String,
        rssi: Int,
        alreadySystemConnected: Bool
    ) {
        discoveredPeripherals[peripheral.identifier] = peripheral
        let matched = !expectedLocalName.isEmpty && name.caseInsensitiveCompare(expectedLocalName) == .orderedSame
        let item = DiscoveredTeslaPeripheral(
            id: peripheral.identifier,
            name: name,
            rssi: rssi,
            matchesVIN: matched,
            alreadySystemConnected: alreadySystemConnected
        )
        if let idx = discoveredItems.firstIndex(where: { $0.id == item.id }) {
            discoveredItems[idx] = item
        } else {
            discoveredItems.append(item)
        }
        discoveredItems.sort {
            ($0.matchesVIN ? 2 : ($0.alreadySystemConnected ? 1 : 0), $0.rssi) >
            ($1.matchesVIN ? 2 : ($1.alreadySystemConnected ? 1 : 0), $1.rssi)
        }
        onDiscoveredChange?(discoveredItems)
        onScanStatsChange?(seenAnyBleIDs.count, discoveredItems.count)
    }
}

// MARK: - CBCentralManagerDelegate & CBPeripheralDelegate

extension TeslaBleReadOnlyManager: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor in
            if state == .poweredOn, pendingScanAfterPowerOn {
                pendingScanAfterPowerOn = false
                beginRealTeslaScan(with: central)
            } else if state == .unauthorized {
                pendingScanAfterPowerOn = false
                onPhaseChange?(.error("请在系统设置 → 隐私与安全性 → 蓝牙 中允许 VoltDash"))
            } else if state != .poweredOn && state != .unknown && state != .resetting {
                pendingScanAfterPowerOn = false
                onPhaseChange?(.error("请开启手机蓝牙"))
            }
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let localName = advName ?? peripheral.name ?? ""
        let advServices = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let rssiVal = RSSI.intValue
        let hasTeslaUUID = advServices.contains(Self.serviceUUID) || advServices.contains(Self.advService16UUID)
        let isTesla = Self.isTeslaLocalName(localName) || hasTeslaUUID

        Task { @MainActor in
            seenAnyBleIDs.insert(peripheral.identifier)
            if isTesla {
                let displayName = localName.isEmpty ? "Tesla BLE" : localName
                upsertDiscoveredTesla(peripheral: peripheral, name: displayName, rssi: rssiVal, alreadySystemConnected: false)
            } else {
                onScanStatsChange?(seenAnyBleIDs.count, discoveredItems.count)
            }
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            onConnectionPresenceChange?(true)
            peripheral.discoverServices([Self.serviceUUID])
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            onConnectionPresenceChange?(false)
            onPhaseChange?(.error("BLE 连接失败: \(error?.localizedDescription ?? "未知错误")"))
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            pollTask?.cancel()
            keepaliveTask?.cancel()
            handshakeTimeoutTask?.cancel()
            enrollVerifyTask?.cancel()
            writeChunkQueue.removeAll()
            isWritingChunk = false
            onConnectionPresenceChange?(false)
            onPhaseChange?(.idle)
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            if let error {
                onPhaseChange?(.error("服务发现失败: \(error.localizedDescription)"))
                return
            }
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
                onPhaseChange?(.error("该设备不是 Tesla 车辆控车蓝牙服务"))
                return
            }
            peripheral.discoverCharacteristics([Self.txCharUUID, Self.rxCharUUID, Self.versionCharUUID], for: service)
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            if let error {
                onPhaseChange?(.error("特征发现失败: \(error.localizedDescription)"))
                return
            }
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
            // Note: Wait for `didUpdateNotificationStateFor` before starting handshake so RX CCCD is active!
            if rxChar == nil {
                onPhaseChange?(.error("未找到 Tesla RX 通知特征"))
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.rxCharUUID else { return }
        let isNotifying = characteristic.isNotifying
        let errDesc = error?.localizedDescription
        Task { @MainActor in
            if let errDesc {
                onPhaseChange?(.error("订阅通知失败: \(errDesc)"))
                return
            }
            if isNotifying && txChar != nil {
                startReadOnlySessionHandshake()
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            isWritingChunk = false
            if let error {
                writeChunkQueue.removeAll()
                onPhaseChange?(.error("BLE 写入失败: \(error.localizedDescription)"))
                return
            }
            drainWriteQueue()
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
