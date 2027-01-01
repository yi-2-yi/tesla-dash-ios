import Foundation

// MARK: - Domains & Wire Flags

public enum TeslaDomain: UInt32, Sendable {
    case broadcast = 0
    case vehicleSecurity = 2
    case infotainment = 3

    public var displayName: String {
        switch self {
        case .broadcast: return "BROADCAST"
        case .vehicleSecurity: return "VCSEC"
        case .infotainment: return "INFOTAINMENT"
        }
    }
}

public enum TeslaMessageFlags {
    public static let encryptResponse: UInt32 = 1 << 1          // 0x02
    public static let compressedZlib: UInt32 = 1 << 3           // 0x08 (vehicle compressed response)
    public static let supportsCompressionZlib: UInt32 = 1 << 4  // 0x10 (client advertises zlib support)

    /// 0x12: Used on CarServer GetVehicleData reads so Tesla 2026.44+ firmware compresses large DriveState replies.
    public static let readTelemetryFlags: UInt32 = encryptResponse | supportsCompressionZlib
}

public enum TeslaSignatureTag: UInt8, Sendable {
    case signatureType = 0
    case domain = 1
    case personalization = 2
    case epoch = 3
    case expiresAt = 4
    case counter = 5
    case challenge = 6
    case flags = 7
    case requestHash = 8
    case fault = 9
    case commandPrefix = 10
    case end = 255
}

public enum TeslaSignatureType: UInt8, Sendable {
    case aesGcm = 0
    case aesGcmPersonalized = 5
    case hmac = 6
    case hmacPersonalized = 8
    case aesGcmResponse = 9
    case aesGcmDetached = 10
}

public enum TeslaMessageFault: UInt32, Sendable {
    case none = 0
    case busy = 1
    case timeout = 2
    case unknownKeyId = 3
    case inactiveKey = 4
    case invalidSignature = 5
    case invalidTokenOrCounter = 6
    case insufficientPrivileges = 7
    case invalidDomains = 8
    case invalidCommand = 9
    case decoding = 10
    case internalError = 11
    case wrongPersonalization = 12
    case badParameter = 13
    case keychainFull = 14
    case incorrectEpoch = 15
    case ivIncorrectLength = 16
    case timeExpired = 17
    case notProvisioned = 18
    case couldNotHashMetadata = 19
    case ttlTooLong = 20
    case remoteAccessDisabled = 21
    case requestMtuExceeded = 24
    case responseMtuExceeded = 25
    case repeatedCounter = 26
    case invalidKeyHandle = 27
    case requiresResponseEncryption = 28
}

// MARK: - Strict Read-Only Telemetry Query Categories

/// The ONLY CarServer requests VoltDash is capable of constructing.
/// Zero mutating VehicleAction commands exist anywhere in this module.
public enum VehicleDataCategory: String, CaseIterable, Sendable {
    case chargeState        // tag 2
    case climateState       // tag 3
    case driveState         // tag 4
    case locationState      // tag 7
    case closuresState      // tag 8
    case tirePressureState  // tag 14
    case mediaState         // tag 15

    public var protoFieldTag: UInt32 {
        switch self {
        case .chargeState: return 2
        case .climateState: return 3
        case .driveState: return 4
        case .locationState: return 7
        case .closuresState: return 8
        case .tirePressureState: return 14
        case .mediaState: return 15
        }
    }
}

// MARK: - Read-Only Request Encoders

public enum TeslaReadOnlyEncoder {
    /// Builds `CarServer.Action { vehicleAction(2): VehicleAction { getVehicleData(1): GetVehicleData { <category> } } }`.
    /// Requests one category at a time to stay well within Tesla BLE MTU limits.
    public static func encodeGetVehicleData(_ category: VehicleDataCategory) -> Data {
        var action = ProtobufWriter()
        action.writeMessage(tag: 2) { vehicleAction in
            vehicleAction.writeMessage(tag: 1) { getVehicleData in
                getVehicleData.writeEmptyMessage(tag: category.protoFieldTag)
            }
        }
        return action.data
    }

    /// Builds `VCSEC.UnsignedMessage { InformationRequest(1): { informationRequestType(1): GET_STATUS(0) } }`.
    public static func encodeVCSECGetStatus() -> Data {
        var unsigned = ProtobufWriter()
        unsigned.writeMessage(tag: 1) { infoReq in
            infoReq.writeUInt32(tag: 1, value: 0) // INFORMATION_REQUEST_TYPE_GET_STATUS
        }
        return unsigned.data
    }

    /// Builds `VCSEC.UnsignedMessage { InformationRequest(1): { informationRequestType(1): GET_WHITELIST_INFO(5) } }`.
    public static func encodeVCSECGetWhitelistInfo() -> Data {
        var unsigned = ProtobufWriter()
        unsigned.writeMessage(tag: 1) { infoReq in
            infoReq.writeUInt32(tag: 1, value: 5) // INFORMATION_REQUEST_TYPE_GET_WHITELIST_INFO
        }
        return unsigned.data
    }

    /// Builds a one-time NFC-card key enrollment request strictly hardcoded to
    /// `Keys.Role.ROLE_VEHICLE_MONITOR (5)` (Tesla's vehicle-enforced Read-Only key role).
    /// Wrapped in `ToVCSECMessage { signedMessage(1): { protobufMessageAsBytes(2), signatureType(3): PRESENT_KEY(2) } }`.
    public static func encodeReadOnlyKeyPairingRequest(publicKeyUncompressed65: Data) -> Data {
        var unsigned = ProtobufWriter()
        unsigned.writeMessage(tag: 16) { whitelistOp in
            // field 5: addKeyToWhitelistAndAddPermissions (PermissionChange)
            whitelistOp.writeMessage(tag: 5) { permChange in
                permChange.writeMessage(tag: 1) { pubKey in
                    pubKey.writeBytes(tag: 1, value: publicKeyUncompressed65)
                }
                // HARDCODED: Keys.Role.ROLE_VEHICLE_MONITOR = 5 (Read-Only)
                permChange.writeUInt32(tag: 4, value: ReadOnlyFirewall.teslaReadOnlyKeyRole)
            }
            // field 6: KeyMetadata { keyFormFactor(1): KEY_FORM_FACTOR_IOS_DEVICE(6) }
            whitelistOp.writeMessage(tag: 6) { meta in
                meta.writeUInt32(tag: 1, value: 6)
            }
        }

        var toVCSEC = ProtobufWriter()
        toVCSEC.writeMessage(tag: 1) { signedMsg in
            signedMsg.writeBytes(tag: 2, value: unsigned.data)
            signedMsg.writeUInt32(tag: 3, value: 2) // SIGNATURE_TYPE_PRESENT_KEY
        }
        return toVCSEC.data
    }

    /// Builds an unencrypted `UniversalMessage.RoutableMessage` carrying `SessionInfoRequest`.
    /// Per Tesla's `vehicle-command` spec, `RoutableMessage.uuid` (field 51) is the 16-byte challenge
    /// authenticated in `TAG_CHALLENGE` of the vehicle's `SessionInfo` HMAC response.
    public static func encodeSessionInfoRequest(
        domain: TeslaDomain,
        clientPublicKey65: Data,
        challenge16: Data,
        routingAddress16: Data
    ) -> Data {
        var msg = ProtobufWriter()
        // to_destination (6)
        msg.writeMessage(tag: 6) { dest in
            dest.writeUInt32(tag: 1, value: domain.rawValue)
        }
        // from_destination (7)
        msg.writeMessage(tag: 7) { from in
            from.writeBytes(tag: 2, value: routingAddress16)
        }
        // session_info_request (14): public_key(1) only
        msg.writeMessage(tag: 14) { req in
            req.writeBytes(tag: 1, value: clientPublicKey65)
        }
        // uuid (51) == challenge
        msg.writeBytes(tag: 51, value: challenge16)
        return msg.data
    }

    /// Wraps an already-encrypted payload + AES-GCM-Personalized signature in `RoutableMessage`.
    public static func encodeSignedRoutableMessage(
        domain: TeslaDomain,
        routingAddress16: Data,
        ciphertext: Data,
        clientPublicKey65: Data,
        epoch: Data,
        nonce12: Data,
        counter: UInt32,
        expiresAt: UInt32,
        tag16: Data,
        uuid16: Data,
        flags: UInt32
    ) -> Data {
        var msg = ProtobufWriter()
        msg.writeMessage(tag: 6) { dest in
            dest.writeUInt32(tag: 1, value: domain.rawValue)
        }
        msg.writeMessage(tag: 7) { from in
            from.writeBytes(tag: 2, value: routingAddress16)
        }
        msg.writeBytes(tag: 10, value: ciphertext)
        msg.writeMessage(tag: 13) { sigData in
            sigData.writeMessage(tag: 1) { keyId in
                keyId.writeBytes(tag: 1, value: clientPublicKey65)
            }
            sigData.writeMessage(tag: 5) { gcm in
                gcm.writeBytes(tag: 1, value: epoch)
                gcm.writeBytes(tag: 2, value: nonce12)
                gcm.writeUInt32(tag: 3, value: counter)
                gcm.writeFixed32(tag: 4, value: expiresAt)
                gcm.writeBytes(tag: 5, value: tag16)
            }
        }
        msg.writeBytes(tag: 51, value: uuid16)
        if flags != 0 {
            msg.writeUInt32(tag: 52, value: flags)
        }
        return msg.data
    }

    /// Wraps an unsigned `ToVCSECMessage` (for NFC tap-to-pair) inside `RoutableMessage`.
    public static func encodeUnsignedVCSECRoutableMessage(
        routingAddress16: Data,
        toVCSECBytes: Data,
        uuid16: Data
    ) -> Data {
        var msg = ProtobufWriter()
        msg.writeMessage(tag: 6) { dest in
            dest.writeUInt32(tag: 1, value: TeslaDomain.vehicleSecurity.rawValue)
        }
        msg.writeMessage(tag: 7) { from in
            from.writeBytes(tag: 2, value: routingAddress16)
        }
        msg.writeBytes(tag: 10, value: toVCSECBytes)
        msg.writeBytes(tag: 51, value: uuid16)
        return msg.data
    }
}

// MARK: - Decoded Wire Envelope & Telemetry Structures

public struct DecodedRoutableMessage: Sendable {
    public var fromDomain: TeslaDomain = .broadcast
    public var toRoutingAddress: Data?
    public var protobufPayload: Data?
    public var sessionInfoBytes: Data?
    public var sessionInfoHmacTag: Data?
    public var aesGcmResponseNonce: Data?
    public var aesGcmResponseCounter: UInt32 = 0
    public var aesGcmResponseTag: Data?
    public var operationStatus: UInt32 = 0
    public var signedMessageFault: TeslaMessageFault = .none
    public var requestUUID: Data?
    public var uuid: Data?
    public var flags: UInt32 = 0

    public var hasEncryptedResponse: Bool {
        aesGcmResponseNonce != nil && aesGcmResponseTag != nil
    }

    public var isZlibCompressed: Bool {
        (flags & TeslaMessageFlags.compressedZlib) != 0
    }
}

public struct DecodedSessionInfo: Sendable {
    public var counter: UInt32 = 0
    public var publicKey: Data = Data()
    public var epoch: Data = Data()
    public var clockTime: UInt32 = 0
    public var status: UInt32 = 0 // 0 = OK, 1 = KEY_NOT_ON_WHITELIST
    public var handle: UInt32 = 0
}

public struct DecodedVCSECStatus: Sendable {
    public var closures: ClosuresTelemetry?
    public var isAwake: Bool?
    public var whitelistOperationStatus: UInt32?
    public var whitelistOperationInfo: UInt32?
}

public struct DecodedVehicleDataPatch: Sendable {
    public var didDecodeDriveState: Bool = false
    public var speedKph: Double?
    public var powerKw: Double?
    public var gear: ShiftGear?
    public var odometerKm: Double?
    public var navigation: NavigationTelemetry?
    public var battery: BatteryTelemetry?
    public var location: LocationTelemetry?
    public var locationLabel: String?
    public var tires: TirePressureTelemetry?
    public var closures: ClosuresTelemetry?
    public var insideTempC: Double?
    public var outsideTempC: Double?
    public var media: ReadOnlyMediaInfo?

    public init() {}
}

// MARK: - Response Decoders

public enum TeslaReadOnlyDecoder {
    private static let milesToKm = 1.609344

    public static func decodeRoutableMessage(_ data: Data) throws -> DecodedRoutableMessage {
        var reader = ProtobufReader(data: data)
        var out = DecodedRoutableMessage()

        while let field = try reader.nextField() {
            switch field.tag {
            case 6: // to_destination
                if let d = field.value.dataValue {
                    var dr = ProtobufReader(data: d)
                    while let df = try dr.nextField() {
                        if df.tag == 2 { out.toRoutingAddress = df.value.dataValue }
                    }
                }
            case 7: // from_destination
                if let d = field.value.dataValue {
                    var dr = ProtobufReader(data: d)
                    while let df = try dr.nextField() {
                        if df.tag == 1, let v = df.value.uint32Value, let dom = TeslaDomain(rawValue: v) {
                            out.fromDomain = dom
                        }
                    }
                }
            case 10:
                out.protobufPayload = field.value.dataValue
            case 12: // signedMessageStatus
                if let d = field.value.dataValue {
                    var sr = ProtobufReader(data: d)
                    while let sf = try sr.nextField() {
                        if sf.tag == 1, let v = sf.value.uint32Value { out.operationStatus = v }
                        if sf.tag == 2, let v = sf.value.uint32Value {
                            out.signedMessageFault = TeslaMessageFault(rawValue: v) ?? .internalError
                        }
                    }
                }
            case 13: // signature_data
                if let d = field.value.dataValue {
                    var sr = ProtobufReader(data: d)
                    while let sf = try sr.nextField() {
                        if sf.tag == 6, let hmacBytes = sf.value.dataValue {
                            var hr = ProtobufReader(data: hmacBytes)
                            while let hf = try hr.nextField() {
                                if hf.tag == 1 { out.sessionInfoHmacTag = hf.value.dataValue }
                            }
                        } else if sf.tag == 9, let respBytes = sf.value.dataValue {
                            var rr = ProtobufReader(data: respBytes)
                            while let rf = try rr.nextField() {
                                if rf.tag == 1 { out.aesGcmResponseNonce = rf.value.dataValue }
                                if rf.tag == 2, let c = rf.value.uint32Value { out.aesGcmResponseCounter = c }
                                if rf.tag == 3 { out.aesGcmResponseTag = rf.value.dataValue }
                            }
                        }
                    }
                }
            case 15:
                out.sessionInfoBytes = field.value.dataValue
            case 50:
                out.requestUUID = field.value.dataValue
            case 51:
                out.uuid = field.value.dataValue
            case 52:
                out.flags = field.value.uint32Value ?? 0
            default:
                break
            }
        }
        return out
    }

    public static func decodeSessionInfo(_ data: Data) throws -> DecodedSessionInfo {
        var reader = ProtobufReader(data: data)
        var info = DecodedSessionInfo()
        while let f = try reader.nextField() {
            switch f.tag {
            case 1: info.counter = f.value.uint32Value ?? 0
            case 2: info.publicKey = f.value.dataValue ?? Data()
            case 3: info.epoch = f.value.dataValue ?? Data()
            case 4: info.clockTime = f.value.uint32Value ?? 0
            case 5: info.status = f.value.uint32Value ?? 0
            case 6: info.handle = f.value.uint32Value ?? 0
            default: break
            }
        }
        return info
    }

    public static func decodeFromVCSECMessage(_ data: Data) throws -> DecodedVCSECStatus {
        var reader = ProtobufReader(data: data)
        var out = DecodedVCSECStatus()

        while let f = try reader.nextField() {
            switch f.tag {
            case 1: // VehicleStatus
                if let vsData = f.value.dataValue {
                    var closures = ClosuresTelemetry()
                    var hasClosures = false
                    var vsr = ProtobufReader(data: vsData)
                    while let vf = try vsr.nextField() {
                        switch vf.tag {
                        case 1: // ClosureStatuses
                            if let csData = vf.value.dataValue {
                                hasClosures = true
                                var csr = ProtobufReader(data: csData)
                                while let cf = try csr.nextField() {
                                    let isOpen = (cf.value.uint32Value ?? 0) == 1 || (cf.value.uint32Value ?? 0) == 2
                                    switch cf.tag {
                                    case 1: closures.frontLeftDoorOpen = isOpen
                                    case 2: closures.frontRightDoorOpen = isOpen
                                    case 3: closures.rearLeftDoorOpen = isOpen
                                    case 4: closures.rearRightDoorOpen = isOpen
                                    case 5: closures.rearTrunkOpen = isOpen
                                    case 6: closures.frontTrunkOpen = isOpen
                                    case 7: closures.chargePortOpen = isOpen
                                    default: break
                                    }
                                }
                            }
                        case 2: // vehicleLockState (1 = LOCKED, 2 = INTERNAL_LOCKED)
                            hasClosures = true
                            let lockVal = vf.value.uint32Value ?? 0
                            closures.locked = (lockVal == 1 || lockVal == 2)
                        case 3: // vehicleSleepStatus (1 = AWAKE, 2 = ASLEEP)
                            if let sleep = vf.value.uint32Value {
                                out.isAwake = (sleep == 1)
                            }
                        default:
                            break
                        }
                    }
                    if hasClosures { out.closures = closures }
                }
            case 4: // CommandStatus -> whitelistOperationStatus(3)
                if let cmdData = f.value.dataValue {
                    var cr = ProtobufReader(data: cmdData)
                    while let cf = try cr.nextField() {
                        if cf.tag == 1 { out.whitelistOperationStatus = cf.value.uint32Value }
                        if cf.tag == 3, let wlData = cf.value.dataValue {
                            var wr = ProtobufReader(data: wlData)
                            while let wf = try wr.nextField() {
                                if wf.tag == 1 { out.whitelistOperationInfo = wf.value.uint32Value }
                                if wf.tag == 3 { out.whitelistOperationStatus = wf.value.uint32Value }
                            }
                        }
                    }
                }
            default:
                break
            }
        }
        return out
    }

    /// Decodes `CarServer.Response` -> `VehicleData` (field 2), or directly decodes `VehicleData` if already unwrapped.
    public static func decodeCarServerResponse(_ data: Data) throws -> DecodedVehicleDataPatch {
        var reader = ProtobufReader(data: data)
        var vehicleDataBytes: Data?

        while let f = try reader.nextField() {
            if f.tag == 2, let bytes = f.value.dataValue {
                vehicleDataBytes = bytes
            }
        }

        return try decodeVehicleData(vehicleDataBytes ?? data)
    }

    public static func decodeVehicleData(_ data: Data) throws -> DecodedVehicleDataPatch {
        var reader = ProtobufReader(data: data)
        var patch = DecodedVehicleDataPatch()

        while let f = try reader.nextField() {
            guard let sub = f.value.dataValue else { continue }
            switch f.tag {
            case 3: // ChargeState
                patch.battery = try decodeChargeState(sub)
            case 4: // ClimateState
                let temps = try decodeClimateState(sub)
                patch.insideTempC = temps.inside
                patch.outsideTempC = temps.outside
            case 5: // DriveState
                try decodeDriveState(sub, into: &patch)
            case 8: // LocationState
                let (loc, label) = try decodeLocationState(sub)
                if let loc { patch.location = loc }
                if let label, !label.isEmpty { patch.locationLabel = label }
            case 9: // ClosuresState
                patch.closures = try decodeClosuresState(sub)
            case 19: // TirePressureState
                patch.tires = try decodeTirePressureState(sub)
            case 20: // MediaState
                patch.media = try decodeMediaState(sub)
            default:
                break
            }
        }
        return patch
    }

    private static func decodeDriveState(_ data: Data, into patch: inout DecodedVehicleDataPatch) throws {
        patch.didDecodeDriveState = true
        var reader = ProtobufReader(data: data)
        var nav = NavigationTelemetry()
        var hasNav = false

        while let f = try reader.nextField() {
            switch f.tag {
            case 1: // ShiftState (oneof Void: 2=P, 3=R, 4=N, 5=D)
                if let ssData = f.value.dataValue {
                    var sr = ProtobufReader(data: ssData)
                    if let sf = try sr.nextField() {
                        switch sf.tag {
                        case 2: patch.gear = .park
                        case 3: patch.gear = .reverse
                        case 4: patch.gear = .neutral
                        case 5: patch.gear = .drive
                        default: patch.gear = .unknown
                        }
                    }
                }
            case 102: // optional_speed (mph integer)
                if let mph = f.value.uint32Value, patch.speedKph == nil {
                    patch.speedKph = Double(mph) * milesToKm
                }
            case 106: // optional_speed_float (mph float — preferred precision)
                if let mphFloat = f.value.floatValue {
                    patch.speedKph = Double(mphFloat) * milesToKm
                }
            case 103: // optional_power (kW signed int32)
                if let kw = f.value.int32Value {
                    patch.powerKw = Double(kw)
                }
            case 105: // odometer_in_hundredths_of_a_mile
                if let odo = f.value.int32Value {
                    patch.odometerKm = (Double(odo) / 100.0) * milesToKm
                }
            case 7: // active_route_destination
                if let dest = f.value.stringValue, !dest.isEmpty {
                    nav.destinationName = dest
                    nav.isActive = true
                    hasNav = true
                }
            case 8: // active_route_minutes_to_arrival
                if let mins = f.value.floatValue, mins > 0 {
                    nav.minutesToArrival = Double(mins)
                    nav.isActive = true
                    hasNav = true
                }
            case 9: // active_route_miles_to_arrival
                if let mi = f.value.floatValue, mi > 0 {
                    nav.kmToArrival = Double(mi) * milesToKm
                    nav.isActive = true
                    hasNav = true
                }
            case 10: // active_route_traffic_minutes_delay
                if let delay = f.value.floatValue {
                    nav.trafficDelayMinutes = Double(delay)
                }
            case 11: // active_route_energy_at_arrival
                if let energy = f.value.floatValue {
                    nav.arrivalEnergyPercent = Double(energy)
                }
            case 12: // active_route_coordinates (LatLong: 1=lat float/double, 2=lon float/double)
                if let llData = f.value.dataValue {
                    var lr = ProtobufReader(data: llData)
                    var dLat: Double?
                    var dLon: Double?
                    while let lf = try lr.nextField() {
                        if lf.tag == 1 {
                            dLat = lf.value.floatValue.map(Double.init) ?? lf.value.doubleValue
                        } else if lf.tag == 2 {
                            dLon = lf.value.floatValue.map(Double.init) ?? lf.value.doubleValue
                        }
                    }
                    if let lat = dLat, let lon = dLon,
                       lat >= -90, lat <= 90, lon >= -180, lon <= 180,
                       abs(lat) > 0.001 || abs(lon) > 0.001 {
                        nav.destinationLatitude = lat
                        nav.destinationLongitude = lon
                        nav.isActive = true
                        hasNav = true
                    }
                }
            default:
                // Safely ignore unknown/undocumented fields (including 2026 monthly mileage history field 21)
                break
            }
        }
        if hasNav {
            if nav.destinationName.isEmpty {
                nav.destinationName = "车机导航目的地"
            }
            patch.navigation = nav
        }
    }

    private static func decodeChargeState(_ data: Data) throws -> BatteryTelemetry {
        var reader = ProtobufReader(data: data)
        var b = BatteryTelemetry()

        while let f = try reader.nextField() {
            switch f.tag {
            case 1: // ChargingState oneof (4=Starting, 5=Charging)
                if let cs = f.value.dataValue {
                    var cr = ProtobufReader(data: cs)
                    if let cf = try cr.nextField() {
                        b.isCharging = (cf.tag == 4 || cf.tag == 5)
                    }
                }
            case 2: // fast_charger_type (2=Supercharger)
                if let ct = f.value.dataValue {
                    var cr = ProtobufReader(data: ct)
                    if let cf = try cr.nextField() {
                        b.isSupercharging = (cf.tag == 2)
                    }
                }
            case 104: b.chargeLimitPercent = Int(f.value.int32Value ?? 80)
            case 111: b.ratedRangeKm = Double(f.value.floatValue ?? 0) * milesToKm
            case 112: b.estRangeKm = Double(f.value.floatValue ?? 0) * milesToKm
            case 114: b.socPercent = Double(f.value.int32Value ?? 0)
            case 115: b.usableSocPercent = Double(f.value.int32Value ?? 0)
            case 119: if let v = f.value.int32Value { b.packVoltage = Double(v) }
            case 121: if let a = f.value.int32Value { b.packCurrentAmps = Double(a) }
            case 122: b.chargerPowerKw = Double(f.value.int32Value ?? 0)
            case 142: if let m = f.value.int32Value { b.minutesToChargeLimit = Int(m) }
            default: break
            }
        }
        return b
    }

    private static func decodeClimateState(_ data: Data) throws -> (inside: Double?, outside: Double?) {
        var reader = ProtobufReader(data: data)
        var inside: Double?
        var outside: Double?
        while let f = try reader.nextField() {
            if f.tag == 101, let v = f.value.floatValue { inside = Double(v) }
            if f.tag == 102, let v = f.value.floatValue { outside = Double(v) }
        }
        return (inside, outside)
    }

    /// Decodes `LocationState`. Returns `(nil, label)` when the vehicle only piggybacks a cut-down
    /// `LocationState` containing `location_name` without coordinates (as Tesla 2026+ firmware does in DriveState replies).
    private static func decodeLocationState(_ data: Data) throws -> (LocationTelemetry?, String?) {
        var reader = ProtobufReader(data: data)
        var plainLat: Double?
        var plainLon: Double?
        var nativeLat: Double?
        var nativeLon: Double?
        var geoLat: Double?
        var geoLon: Double?
        var correctedLat: Double?
        var correctedLon: Double?
        var heading: Double = 0
        var label: String = ""

        while let f = try reader.nextField() {
            switch f.tag {
            case 101: if let v = f.value.floatValue { plainLat = Double(v) }
            case 102: if let v = f.value.floatValue { plainLon = Double(v) }
            case 103: if let v = f.value.uint32Value { heading = Double(v) }
            case 106: if let v = f.value.floatValue { nativeLat = Double(v) }
            case 107: if let v = f.value.floatValue { nativeLon = Double(v) }
            case 109: if let v = f.value.floatValue { correctedLat = Double(v) }
            case 110: if let v = f.value.floatValue { correctedLon = Double(v) }
            case 113: if let s = f.value.stringValue { label = s }
            case 114: if let v = f.value.floatValue { geoLat = Double(v) }
            case 115: if let v = f.value.floatValue { geoLon = Double(v) }
            case 116: if heading == 0, let v = f.value.floatValue { heading = Double(v) }
            default: break
            }
        }

        func isPlausible(_ lat: Double?, _ lon: Double?) -> (Double, Double)? {
            guard let lat, let lon,
                  lat >= -90, lat <= 90, lon >= -180, lon <= 180,
                  abs(lat) > 0.001 || abs(lon) > 0.001 else {
                return nil
            }
            return (lat, lon)
        }

        // Priority: China GCJ-02 corrected (109/110) -> native (106/107) -> plain (101/102) -> raw geo (114/115)
        if let (lat, lon) = isPlausible(correctedLat, correctedLon) {
            return (LocationTelemetry(
                latitude: lat,
                longitude: lon,
                headingDeg: heading,
                isGCJ02Corrected: true,
                locationLabel: label,
                isValid: true,
                updatedAt: .now
            ), label)
        }
        if let (lat, lon) = isPlausible(nativeLat, nativeLon)
            ?? isPlausible(plainLat, plainLon)
            ?? isPlausible(geoLat, geoLon) {
            return (LocationTelemetry(
                latitude: lat,
                longitude: lon,
                headingDeg: heading,
                isGCJ02Corrected: false,
                locationLabel: label,
                isValid: true,
                updatedAt: .now
            ), label)
        }

        // No coordinates in this packet — DO NOT synthesize fake coordinates!
        return (nil, label.isEmpty ? nil : label)
    }

    private static func decodeClosuresState(_ data: Data) throws -> ClosuresTelemetry {
        var reader = ProtobufReader(data: data)
        var c = ClosuresTelemetry()
        while let f = try reader.nextField() {
            switch f.tag {
            case 101: c.frontLeftDoorOpen = f.value.boolValue ?? false
            case 102: c.rearLeftDoorOpen = f.value.boolValue ?? false
            case 103: c.frontRightDoorOpen = f.value.boolValue ?? false
            case 104: c.rearRightDoorOpen = f.value.boolValue ?? false
            case 105: c.frontTrunkOpen = f.value.boolValue ?? false
            case 106: c.rearTrunkOpen = f.value.boolValue ?? false
            case 113: c.locked = f.value.boolValue ?? false
            case 19: // SentryModeState oneof (3=Armed, 4=Aware, 5=Panic)
                if let sm = f.value.dataValue {
                    var sr = ProtobufReader(data: sm)
                    if let sf = try sr.nextField() {
                        c.sentryActive = (sf.tag == 3 || sf.tag == 4 || sf.tag == 5)
                    }
                }
            default: break
            }
        }
        return c
    }

    private static func decodeTirePressureState(_ data: Data) throws -> TirePressureTelemetry {
        var reader = ProtobufReader(data: data)
        var t = TirePressureTelemetry()
        while let f = try reader.nextField() {
            switch f.tag {
            case 2: if let v = f.value.floatValue, v > 0 { t.frontLeftBar = Double(v) }
            case 3: if let v = f.value.floatValue, v > 0 { t.frontRightBar = Double(v) }
            case 4: if let v = f.value.floatValue, v > 0 { t.rearLeftBar = Double(v) }
            case 5: if let v = f.value.floatValue, v > 0 { t.rearRightBar = Double(v) }
            case 10, 14: if f.value.boolValue == true { t.warningFL = true }
            case 11, 15: if f.value.boolValue == true { t.warningFR = true }
            case 12, 16: if f.value.boolValue == true { t.warningRL = true }
            case 13, 17: if f.value.boolValue == true { t.warningRR = true }
            case 18: if let v = f.value.floatValue, v > 0 { t.recommendedFrontBar = Double(v) }
            case 19: if let v = f.value.floatValue, v > 0 { t.recommendedRearBar = Double(v) }
            default: break
            }
        }
        return t
    }

    private static func decodeMediaState(_ data: Data) throws -> ReadOnlyMediaInfo {
        var reader = ProtobufReader(data: data)
        var m = ReadOnlyMediaInfo()
        while let f = try reader.nextField() {
            switch f.tag {
            case 3: m.artist = f.value.stringValue ?? ""
            case 4: m.title = f.value.stringValue ?? ""
            case 9: m.isPlaying = (f.value.uint32Value == 1)
            default: break
            }
        }
        return m
    }
}
