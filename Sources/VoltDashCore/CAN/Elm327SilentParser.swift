import Foundation

/// Builds strict listen-only ELM327 / STN / OBDLink initialization sequences and parses
/// passive `ATMA` / `STMA` ASCII CAN bus frame lines without ever sending a CAN transmit frame.
public final class Elm327SilentParser: @unchecked Sendable {
    /// Strict hardware listen-only init sequence.
    /// `ATCSM0` engages CAN Silent Monitoring (transceiver never drives CAN-H/CAN-L or sends ACKs).
    public static let standardSilentInitCommands: [String] = [
        "ATZ",
        "ATE0",
        "ATL0",
        "ATS0",
        "ATH1",
        "ATAL",
        "ATCAF0",
        "ATSP6",
        "ATCSM0"
    ]

    /// STN/OBDLink hardware pass filters to drastically lower BLE bandwidth & phone battery drain
    /// while streaming turn signals, speed, gear, power, SoC, and Autopilot at 60Hz+.
    public static let stnPassFilterCommands: [String] = [
        "STFCP",
        "STFAP 3F5,7FF", // Turn signals, hazard, headlights
        "STFAP 257,7FF", // Vehicle speed
        "STFAP 118,7FF", // Gear, brake, accel pedal
        "STFAP 132,7FF", // HV Voltage & Current (Power kW)
        "STFAP 292,7FF", // UI Battery SoC
        "STFAP 352,7FF", // Remaining/Full pack energy
        "STFAP 399,7FF", // Autopilot, blind-spot, speed limit
        "STFAP 129,7FF", // Steering angle
        "STMA"
    ]

    public static let genericElmMonitorCommand = "ATMA"

    private let lock = NSLock()
    private var lineBuffer = ""

    public init() {}

    /// Feeds raw BLE UART/GATT ASCII bytes and returns any parsed valid 11-bit CAN frames.
    public func ingest(chunk: Data) -> [CanFrame] {
        guard let text = String(data: chunk, encoding: .ascii) ?? String(data: chunk, encoding: .utf8) else {
            return []
        }

        return lock.withLock {
            lineBuffer.append(text)
            if lineBuffer.count > 4096 {
                lineBuffer = String(lineBuffer.suffix(1024))
            }

            var frames: [CanFrame] = []
            let separators = CharacterSet(charactersIn: "\r\n>")
            var parts = lineBuffer.components(separatedBy: separators)

            // Keep the trailing incomplete token in the buffer unless chunk ended on a delimiter.
            if let last = text.last, last == "\r" || last == "\n" || last == ">" {
                lineBuffer = ""
            } else {
                lineBuffer = parts.popLast() ?? ""
            }

            for rawLine in parts {
                if let frame = Self.parseLine(rawLine) {
                    frames.append(frame)
                }
            }
            return frames
        }
    }

    /// Parses compact (`ATS0` + `ATH1`) or space-separated ASCII CAN monitor lines:
    /// e.g. `"3F50100001000000000"` or `"3F5 01 00 00 10 00 00 00 00"`.
    public static func parseLine(_ raw: String) -> CanFrame? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .uppercased()

        // 3 hex chars for 11-bit CAN ID + at least 2 hex chars (1 byte), max 16 hex chars (8 bytes)
        guard cleaned.count >= 5, cleaned.count <= 19, (cleaned.count - 3) % 2 == 0 else {
            return nil
        }

        let idHex = String(cleaned.prefix(3))
        guard let canId = UInt16(idHex, radix: 16), canId <= 0x7FF else {
            return nil
        }

        let payloadHex = cleaned.dropFirst(3)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(payloadHex.count / 2)

        var idx = payloadHex.startIndex
        while idx < payloadHex.endIndex {
            let next = payloadHex.index(idx, offsetBy: 2)
            guard let byte = UInt8(payloadHex[idx..<next], radix: 16) else {
                return nil
            }
            bytes.append(byte)
            idx = next
        }
        return CanFrame(id: canId, data: bytes)
    }

    public func reset() {
        lock.withLock {
            lineBuffer.removeAll(keepingCapacity: false)
        }
    }
}
