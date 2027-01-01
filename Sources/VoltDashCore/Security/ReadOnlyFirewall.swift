import Foundation

/// Errors thrown whenever any caller attempts to transmit a non-read-only payload.
public enum ReadOnlyViolationError: Error, LocalizedError, Equatable, Sendable {
    case disallowedTeslaDomain(UInt32)
    case disallowedTeslaPayload(String)
    case nonReadOnlyKeyRole(UInt32)
    case disallowedCanCommand(String)
    case rawCanTransmitForbidden(String)

    public var errorDescription: String? {
        switch self {
        case .disallowedTeslaDomain(let domain):
            return "Blocked outbound Tesla frame for disallowed domain (\(domain)). Only read-only domains are permitted."
        case .disallowedTeslaPayload(let reason):
            return "Blocked mutating Tesla BLE payload: \(reason). VoltDash is strictly read-only."
        case .nonReadOnlyKeyRole(let role):
            return "Blocked key pairing with role \(role). Only ROLE_VEHICLE_MONITOR (5) read-only pairing is permitted."
        case .disallowedCanCommand(let cmd):
            return "Blocked non-allowlisted OBD/CAN command '\(cmd)'. Only passive listen-only setup commands are permitted."
        case .rawCanTransmitForbidden(let frame):
            return "Blocked raw CAN bus transmission '\(frame)'. Hardware listen-only mode forbids writing onto CAN bus."
        }
    }
}

/// Classification of every outbound frame inspected by `ReadOnlyFirewall`.
public enum ReadOnlyAuditCategory: String, Sendable {
    case teslaSessionHandshake = "BLE Session Handshake"
    case teslaReadOnlyPairing = "BLE Read-Only Key Pair (ROLE_VEHICLE_MONITOR)"
    case teslaVCSECStatusQuery = "VCSEC Passive Status Read"
    case teslaCarServerGetVehicleData = "CarServer GetVehicleData Read"
    case canSilentInitCommand = "OBD/CAN Silent Listen-Only Config"
    case blockedWriteAttempt = "BLOCKED Mutating/Write Attempt"
}

public struct ReadOnlyAuditEvent: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let category: ReadOnlyAuditCategory
    public let detail: String
    public let allowed: Bool

    public init(
        id: UUID = UUID(),
        timestamp: Date = .now,
        category: ReadOnlyAuditCategory,
        detail: String,
        allowed: Bool
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.detail = detail
        self.allowed = allowed
    }
}

/// Runtime wire-level Read-Only Firewall sitting directly in front of CoreBluetooth writes.
///
/// Architectural guarantees:
/// 1. Tesla BLE: Only allows:
///    - `SessionInfoRequest` (handshake)
///    - `VCSEC.InformationRequest` (status / whitelist info read)
///    - One-time `WhitelistOperation.addKeyToWhitelistAndAddPermissions` strictly locked to `ROLE_VEHICLE_MONITOR (5)`
///    - `CarServer.Action -> VehicleAction(field 1: GetVehicleData)` with ZERO other `VehicleAction` fields present.
/// 2. OBD-II / CAN BLE: Only allows passive configuration & listen-only AT/ST commands (`AT CSM0`, `ATMA`, `STMA`, filters).
///    Rejects EVERY CAN transmit frame or mutating diagnostic request (UDS 0x2E/0x31/etc.).
public final class ReadOnlyFirewall: @unchecked Sendable {
    public static let teslaReadOnlyKeyRole: UInt32 = 5 // Keys.Role.ROLE_VEHICLE_MONITOR

    private let lock = NSLock()
    private var _allowedReadCount: Int = 0
    private var _blockedWriteCount: Int = 0
    private var _recentEvents: [ReadOnlyAuditEvent] = []
    private let maxAuditHistory = 60

    public init() {}

    public var allowedReadCount: Int {
        lock.withLock { _allowedReadCount }
    }

    public var blockedWriteCount: Int {
        lock.withLock { _blockedWriteCount }
    }

    public var recentEvents: [ReadOnlyAuditEvent] {
        lock.withLock { _recentEvents }
    }

    // MARK: - Tesla BLE Outbound Validation

    /// Validates an unencrypted Tesla BLE `RoutableMessage` BEFORE encryption & CoreBluetooth write.
    /// Every field is inspected at the protobuf wire level so no mutating command can ever slip past.
    public func validateTeslaOutbound(
        domain: TeslaDomain,
        payloadKind: TeslaOutboundPayloadKind
    ) throws {
        switch payloadKind {
        case .sessionInfoRequest:
            record(category: .teslaSessionHandshake, detail: "Domain \(domain.displayName) session handshake", allowed: true)

        case .vcsecUnsignedMessage(let rawVCSECBytes):
            guard domain == .vehicleSecurity else {
                record(category: .blockedWriteAttempt, detail: "VCSEC payload addressed to \(domain.displayName)", allowed: false)
                throw ReadOnlyViolationError.disallowedTeslaDomain(domain.rawValue)
            }
            try inspectVCSECWireBytes(rawVCSECBytes)

        case .carServerAction(let rawActionBytes):
            guard domain == .infotainment else {
                record(category: .blockedWriteAttempt, detail: "CarServer payload addressed to \(domain.displayName)", allowed: false)
                throw ReadOnlyViolationError.disallowedTeslaDomain(domain.rawValue)
            }
            try inspectCarServerActionWireBytes(rawActionBytes)
        }
    }

    /// Inspects raw `VCSEC.UnsignedMessage` wire bytes (or `ToVCSECMessage` wrapper).
    /// Allows ONLY:
    /// - field 1 (`InformationRequest`)
    /// - field 16 (`WhitelistOperation`) ONLY if it contains field 5 (`addKeyToWhitelistAndAddPermissions`)
    ///   with `keyRole == 5` (`ROLE_VEHICLE_MONITOR`), and NO remove/modify/owner/driver role operations.
    /// Explicitly blocks field 2 (`RKEAction`: lock/unlock/wake/drive), field 4 (`ClosureMoveRequest`), etc.
    public func inspectVCSECWireBytes(_ bytes: Data) throws {
        // Handle both ToVCSECMessage (field 1 = SignedMessage -> field 2 = UnsignedMessage) and direct UnsignedMessage.
        var reader = ProtobufReader(data: bytes)
        var fields: [(tag: UInt32, wire: ProtobufWireType, value: ProtobufValue)] = []
        while let field = try? reader.nextField() {
            fields.append(field)
        }

        if fields.isEmpty {
            record(category: .blockedWriteAttempt, detail: "Empty VCSEC payload rejected", allowed: false)
            throw ReadOnlyViolationError.disallowedTeslaPayload("Empty VCSEC message")
        }

        // Unwrap ToVCSECMessage if field 1 contains SignedMessage(field 2 = bytes)
        if fields.count == 1, fields[0].tag == 1, case .bytes(let innerSigned) = fields[0].value {
            var signedReader = ProtobufReader(data: innerSigned)
            var innerUnsigned: Data?
            var looksLikeSignedWrapper = false
            while let sf = try? signedReader.nextField() {
                if sf.tag == 2, case .bytes(let u) = sf.value {
                    innerUnsigned = u
                    looksLikeSignedWrapper = true
                } else if sf.tag == 3 {
                    looksLikeSignedWrapper = true
                }
            }
            if looksLikeSignedWrapper, let unwrapped = innerUnsigned {
                try inspectUnsignedVCSECMessage(unwrapped)
                return
            }
        }

        try inspectUnsignedVCSECMessage(bytes)
    }

    private func inspectUnsignedVCSECMessage(_ bytes: Data) throws {
        var reader = ProtobufReader(data: bytes)
        var sawAllowed = false

        while let field = try? reader.nextField() {
            switch field.tag {
            case 1:
                // InformationRequest (GET_STATUS / GET_WHITELIST_INFO / GET_WHITELIST_ENTRY_INFO)
                sawAllowed = true
                record(category: .teslaVCSECStatusQuery, detail: "VCSEC InformationRequest (read-only)", allowed: true)

            case 16:
                // WhitelistOperation — ONLY permit addKeyToWhitelistAndAddPermissions (field 5) with ROLE_VEHICLE_MONITOR (5)
                guard case .bytes(let wlBytes) = field.value else {
                    record(category: .blockedWriteAttempt, detail: "Malformed WhitelistOperation", allowed: false)
                    throw ReadOnlyViolationError.disallowedTeslaPayload("Malformed WhitelistOperation")
                }
                try inspectWhitelistOperation(wlBytes)
                sawAllowed = true

            case 2:
                record(category: .blockedWriteAttempt, detail: "Blocked VCSEC RKEAction (lock/unlock/wake/remote drive)", allowed: false)
                throw ReadOnlyViolationError.disallowedTeslaPayload("VCSEC RKEAction (field 2) is strictly forbidden")

            case 4:
                record(category: .blockedWriteAttempt, detail: "Blocked VCSEC ClosureMoveRequest (doors/trunk/frunk/charge port)", allowed: false)
                throw ReadOnlyViolationError.disallowedTeslaPayload("VCSEC ClosureMoveRequest (field 4) is strictly forbidden")

            default:
                record(category: .blockedWriteAttempt, detail: "Blocked unknown VCSEC tag \(field.tag)", allowed: false)
                throw ReadOnlyViolationError.disallowedTeslaPayload("Unknown/disallowed VCSEC tag \(field.tag)")
            }
        }

        if !sawAllowed {
            record(category: .blockedWriteAttempt, detail: "VCSEC payload contained no allowlisted read operation", allowed: false)
            throw ReadOnlyViolationError.disallowedTeslaPayload("No allowlisted VCSEC read field found")
        }
    }

    private func inspectWhitelistOperation(_ wlBytes: Data) throws {
        var wlReader = ProtobufReader(data: wlBytes)
        var foundAddWithRole = false

        while let f = try? wlReader.nextField() {
            switch f.tag {
            case 5:
                // PermissionChange: field 1 = PublicKey, field 3 = secondsToBeActive, field 4 = Keys.Role
                guard case .bytes(let permBytes) = f.value else {
                    throw ReadOnlyViolationError.disallowedTeslaPayload("Invalid PermissionChange bytes")
                }
                var permReader = ProtobufReader(data: permBytes)
                var role: UInt32 = 0
                while let pf = try? permReader.nextField() {
                    if pf.tag == 4, case .varint(let v) = pf.value {
                        role = UInt32(truncatingIfNeeded: v)
                    }
                }
                guard role == Self.teslaReadOnlyKeyRole else {
                    record(category: .blockedWriteAttempt, detail: "Blocked non-read-only key role \(role)", allowed: false)
                    throw ReadOnlyViolationError.nonReadOnlyKeyRole(role)
                }
                foundAddWithRole = true

            case 6:
                // KeyMetadata (formFactor = IOS_DEVICE) — safe metadata
                continue

            default:
                // Blocks addPublicKeyToWhitelist(1), remove(2), addPermissions(3), update(7), replaceKey(17), etc.
                record(category: .blockedWriteAttempt, detail: "Blocked disallowed WhitelistOperation field \(f.tag)", allowed: false)
                throw ReadOnlyViolationError.disallowedTeslaPayload("Disallowed WhitelistOperation tag \(f.tag)")
            }
        }

        guard foundAddWithRole else {
            record(category: .blockedWriteAttempt, detail: "WhitelistOperation missing ROLE_VEHICLE_MONITOR", allowed: false)
            throw ReadOnlyViolationError.nonReadOnlyKeyRole(0)
        }

        record(category: .teslaReadOnlyPairing, detail: "Pair key locked to ROLE_VEHICLE_MONITOR (5)", allowed: true)
    }

    /// Inspects raw `CarServer.Action` wire bytes.
    /// Allows ONLY `Action.vehicleAction (tag 2)` -> `VehicleAction.getVehicleData (tag 1)`.
    /// Rejects ALL other `VehicleAction` tags (climate, charge, media, lights, windows, PIN, sentry, etc.).
    public func inspectCarServerActionWireBytes(_ bytes: Data) throws {
        var actionReader = ProtobufReader(data: bytes)
        var vehicleActionBytes: Data?

        while let f = try? actionReader.nextField() {
            if f.tag == 2, case .bytes(let va) = f.value {
                vehicleActionBytes = va
            } else {
                record(category: .blockedWriteAttempt, detail: "Blocked non-VehicleAction CarServer field \(f.tag)", allowed: false)
                throw ReadOnlyViolationError.disallowedTeslaPayload("Disallowed CarServer.Action tag \(f.tag)")
            }
        }

        guard let vaBytes = vehicleActionBytes else {
            record(category: .blockedWriteAttempt, detail: "CarServer.Action missing VehicleAction", allowed: false)
            throw ReadOnlyViolationError.disallowedTeslaPayload("Missing VehicleAction")
        }

        var vaReader = ProtobufReader(data: vaBytes)
        var foundGetVehicleData = false

        while let vf = try? vaReader.nextField() {
            if vf.tag == 1 {
                foundGetVehicleData = true
            } else {
                record(category: .blockedWriteAttempt, detail: "Blocked mutating CarServer.VehicleAction field \(vf.tag)", allowed: false)
                throw ReadOnlyViolationError.disallowedTeslaPayload("Mutating VehicleAction tag \(vf.tag) is strictly forbidden")
            }
        }

        guard foundGetVehicleData else {
            record(category: .blockedWriteAttempt, detail: "VehicleAction missing GetVehicleData(1)", allowed: false)
            throw ReadOnlyViolationError.disallowedTeslaPayload("VehicleAction must contain only GetVehicleData(1)")
        }

        record(category: .teslaCarServerGetVehicleData, detail: "CarServer GetVehicleData (read-only)", allowed: true)
    }

    // MARK: - Passive Silent CAN / OBD-II Command Validation

    /// Strict allowlist of passive ELM327 / STN11xx / OBDLink commands.
    /// Zero OBD PID queries (01/02/03/22), zero UDS writes (2E/31/27), zero CAN transmit frames are permitted.
    private static let allowedCanExactCommands: Set<String> = [
        "ATZ",      // Reset adapter
        "ATD",      // Set defaults
        "ATE0",     // Echo off
        "ATL0",     // Linefeeds off
        "ATS0",     // Spaces off (compact framing)
        "ATH1",     // Headers on (include 11-bit CAN ID)
        "ATAL",     // Allow long messages
        "ATCAF0",   // CAN auto-formatting off (raw passive frame monitoring)
        "ATSP6",    // ISO 15765-4 CAN 11-bit 500 kbaud (Tesla Vehicle Bus)
        "ATCSM0",   // CAN Silent Monitoring ON (hardware listen-only: ZERO ACK / ZERO TX!)
        "ATMA",     // Monitor All passive bus traffic
        "STMA",     // STN Monitor All passive bus traffic
        "STFCP",    // Clear STN pass filters
        "STFAC",    // Clear STN all filters
        "STFAP",    // Add STN pass filter (validated with prefix below)
        "ATMR",     // Monitor Receiver (validated with prefix below)
        "ATMT",     // Monitor Transmitter (validated with prefix below)
        "ATI"       // Read adapter firmware identity string
    ]

    private static let allowedCanPrefixPatterns: [String] = [
        "ATCRA",    // Set passive CAN receive address filter (11-bit hex ID)
        "STFAP ",   // STN pass filter (ID,mask)
        "STFAP",    // STN pass filter compact
        "ATCF",     // CAN ID filter (read-only hardware filter)
        "ATCM"      // CAN ID mask (read-only hardware filter)
    ]

    /// Validates an ASCII command string before writing to a BLE CAN/OBD-II dongle.
    /// Guarantees hardware listen-only behavior — NO data is ever transmitted onto the vehicle CAN bus.
    public func validateCanAdapterCommand(_ rawCommand: String) throws -> Data {
        let trimmed = rawCommand
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        let normalizedNoSpaces = trimmed.replacingOccurrences(of: " ", with: "")

        // Permit single carriage return used only to pause ATMA/STMA monitoring cleanly.
        if trimmed.isEmpty && (rawCommand == "\r" || rawCommand == "\r\n") {
            record(category: .canSilentInitCommand, detail: "Pause CAN passive monitor (CR)", allowed: true)
            return Data("\r".utf8)
        }

        // Explicitly reject raw hex CAN frames (anything not starting with AT or ST).
        guard normalizedNoSpaces.hasPrefix("AT") || normalizedNoSpaces.hasPrefix("ST") else {
            record(category: .blockedWriteAttempt, detail: "Blocked raw CAN/OBD TX frame: \(trimmed)", allowed: false)
            throw ReadOnlyViolationError.rawCanTransmitForbidden(trimmed)
        }

        // Explicitly block any command that disables silent monitoring (AT CSM1) or changes CAN TX header (AT SH / AT CP).
        if normalizedNoSpaces == "ATCSM1" || normalizedNoSpaces.hasPrefix("ATSH") || normalizedNoSpaces.hasPrefix("ATCP") {
            record(category: .blockedWriteAttempt, detail: "Blocked CAN TX/Active mode command: \(trimmed)", allowed: false)
            throw ReadOnlyViolationError.disallowedCanCommand(trimmed)
        }

        let isExactAllowed = Self.allowedCanExactCommands.contains(normalizedNoSpaces)
        let isFilterAllowed = Self.allowedCanPrefixPatterns.contains { prefix in
            guard trimmed.hasPrefix(prefix) || normalizedNoSpaces.hasPrefix(prefix) else { return false }
            let suffix = String(normalizedNoSpaces.dropFirst(prefix.replacingOccurrences(of: " ", with: "").count))
            // Only hex digits and optional comma (for STN ID,MASK filter)
            let validChars = CharacterSet(charactersIn: "0123456789ABCDEF,")
            return !suffix.isEmpty && suffix.count <= 9 && suffix.unicodeScalars.allSatisfy { validChars.contains($0) }
        }

        guard isExactAllowed || isFilterAllowed else {
            record(category: .blockedWriteAttempt, detail: "Blocked non-allowlisted adapter command: \(trimmed)", allowed: false)
            throw ReadOnlyViolationError.disallowedCanCommand(trimmed)
        }

        record(category: .canSilentInitCommand, detail: "CAN Silent Command: \(trimmed)", allowed: true)
        return Data((trimmed + "\r").utf8)
    }

    private func record(category: ReadOnlyAuditCategory, detail: String, allowed: Bool) {
        lock.withLock {
            if allowed {
                _allowedReadCount += 1
            } else {
                _blockedWriteCount += 1
            }
            _recentEvents.insert(
                ReadOnlyAuditEvent(category: category, detail: detail, allowed: allowed),
                at: 0
            )
            if _recentEvents.count > maxAuditHistory {
                _recentEvents.removeLast(_recentEvents.count - maxAuditHistory)
            }
        }
    }
}

/// Typed outbound payload categories accepted by `ReadOnlyFirewall`.
public enum TeslaOutboundPayloadKind: Sendable {
    case sessionInfoRequest
    case vcsecUnsignedMessage(Data)
    case carServerAction(Data)
}
