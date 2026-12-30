import Foundation

/// Hex string <-> Data conversion helpers shared by BLE driver and GATT Inspector.
enum HexCoding {
    static func data(from hex: String) -> Data? {
        let cleaned = hex
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: ":", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(cleaned.count / 2)
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let byte = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        return Data(bytes)
    }

    static func hexString(from data: Data, separator: String = " ") -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: separator)
    }
}

/// JSON-driven protocol definition loaded from Resources/link_gen2_protocol.json.
/// Allows patching UUIDs, command payloads, and packet layouts in Phase 2 without
/// rewriting the CoreBluetooth state machine.
struct LinkProtocolConfig: Codable {
    let schemaVersion: Int
    let deviceName: String
    let fccId: String
    let status: String
    let notes: String
    let scanHints: ScanHints
    let restoreIdentifier: String
    let autoConnect: Bool
    let primaryServiceUUID: String
    let characteristics: Characteristics
    let commands: Commands
    let packetParsers: PacketParsers

    struct ScanHints: Codable {
        let nameSubstrings: [String]
        let serviceUUIDs: [String]
        let knownNordicServices: [String: String]
    }

    struct Characteristics: Codable {
        let shotNotifyUUID: String
        let pinButtonNotifyUUID: String
        let gpsNotifyUUID: String
        let statusNotifyUUID: String
        let commandWriteUUID: String
        let batteryLevelUUID: String
        let firmwareRevisionUUID: String
        let manufacturerNameUUID: String
    }

    struct Commands: Codable {
        let syncPacketsHex: String
        let ackPacketHex: String
        let requestStatusHex: String
        let startRoundHex: String
        let stopRoundHex: String
    }

    struct PacketParsers: Codable {
        let endianness: String
        let shot: PacketLayout
        let pinMark: PacketLayout
        let gpsFix: GpsLayout
    }

    struct PacketLayout: Codable {
        let enabled: Bool
        let minLengthBytes: Int
        let opcodeOffset: Int
        let opcodeValueHex: String
        let timestampOffset: Int
        let timestampFormat: String
        let latitudeOffset: Int
        let latitudeFormat: String
        let longitudeOffset: Int
        let longitudeFormat: String
        let accuracyOffset: Int
        let accuracyFormat: String
        let sensorFrameOffset: Int?
        let sensorFrameLength: Int?
        let sensorFrameFormat: String?
    }

    struct GpsLayout: Codable {
        let enabled: Bool
        let minLengthBytes: Int
        let opcodeOffset: Int
        let opcodeValueHex: String
        let latitudeOffset: Int
        let latitudeFormat: String
        let longitudeOffset: Int
        let longitudeFormat: String
        let accuracyOffset: Int
        let accuracyFormat: String
    }

    var isConfiguredForShotParsing: Bool {
        !characteristics.shotNotifyUUID.isEmpty || packetParsers.shot.enabled || packetParsers.pinMark.enabled
    }

    static func loadBundled() -> LinkProtocolConfig {
        guard let url = Bundle.main.url(forResource: "link_gen2_protocol", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(LinkProtocolConfig.self, from: data) else {
            return .fallback
        }
        return config
    }

    static func load(from url: URL) throws -> LinkProtocolConfig {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(LinkProtocolConfig.self, from: data)
    }

    static let fallback = LinkProtocolConfig(
        schemaVersion: 1,
        deviceName: "Arccos Link Gen 2",
        fccId: "2ACQZ-L1",
        status: "placeholder-awaiting-gatt-capture",
        notes: "Awaiting GATT capture.",
        scanHints: ScanHints(
            nameSubstrings: ["arccos", "link", "caddie", "2acqz"],
            serviceUUIDs: ["FE59", "00001530-1212-EFDE-1523-785FEABCD123", "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"],
            knownNordicServices: ["FE59": "Nordic Secure DFU", "180F": "Battery Service"]
        ),
        restoreIdentifier: "com.opencaddie.ble.linkgen2",
        autoConnect: true,
        primaryServiceUUID: "",
        characteristics: Characteristics(
            shotNotifyUUID: "",
            pinButtonNotifyUUID: "",
            gpsNotifyUUID: "",
            statusNotifyUUID: "",
            commandWriteUUID: "",
            batteryLevelUUID: "2A19",
            firmwareRevisionUUID: "2A26",
            manufacturerNameUUID: "2A29"
        ),
        commands: Commands(
            syncPacketsHex: "",
            ackPacketHex: "",
            requestStatusHex: "",
            startRoundHex: "",
            stopRoundHex: ""
        ),
        packetParsers: PacketParsers(
            endianness: "little",
            shot: PacketLayout(
                enabled: false, minLengthBytes: 12, opcodeOffset: 0, opcodeValueHex: "01",
                timestampOffset: -1, timestampFormat: "uint32_unix_s",
                latitudeOffset: -1, latitudeFormat: "int32_e7",
                longitudeOffset: -1, longitudeFormat: "int32_e7",
                accuracyOffset: -1, accuracyFormat: "uint16_dm",
                sensorFrameOffset: -1, sensorFrameLength: 6, sensorFrameFormat: "int8_symbols"
            ),
            pinMark: PacketLayout(
                enabled: false, minLengthBytes: 1, opcodeOffset: 0, opcodeValueHex: "02",
                timestampOffset: -1, timestampFormat: "uint32_unix_s",
                latitudeOffset: -1, latitudeFormat: "int32_e7",
                longitudeOffset: -1, longitudeFormat: "int32_e7",
                accuracyOffset: -1, accuracyFormat: "uint16_dm",
                sensorFrameOffset: nil, sensorFrameLength: nil, sensorFrameFormat: nil
            ),
            gpsFix: GpsLayout(
                enabled: false, minLengthBytes: 8, opcodeOffset: 0, opcodeValueHex: "03",
                latitudeOffset: -1, latitudeFormat: "int32_e7",
                longitudeOffset: -1, longitudeFormat: "int32_e7",
                accuracyOffset: -1, accuracyFormat: "uint16_dm"
            )
        )
    )
}

enum LinkDecodedPacket: Equatable {
    case shot(ShotEvent)
    case pinMark(ShotEvent)
    case gpsFix(latitude: Double, longitude: Double, accuracyMeters: Double)
}

/// Configurable binary packet parser driven by `LinkProtocolConfig.packetParsers`.
struct LinkPacketParser {
    let config: LinkProtocolConfig

    private var isLittleEndian: Bool {
        config.packetParsers.endianness.lowercased() != "big"
    }

    func parse(data: Data, fallbackLat: Double, fallbackLon: Double, fallbackAcc: Double, now: Date = Date()) -> LinkDecodedPacket? {
        let bytes = [UInt8](data)

        if config.packetParsers.shot.enabled,
           let event = decodeShotLike(bytes, layout: config.packetParsers.shot, eventType: .shot, fallbackLat: fallbackLat, fallbackLon: fallbackLon, fallbackAcc: fallbackAcc, now: now) {
            return .shot(event)
        }
        if config.packetParsers.pinMark.enabled,
           let event = decodeShotLike(bytes, layout: config.packetParsers.pinMark, eventType: .pinMark, fallbackLat: fallbackLat, fallbackLon: fallbackLon, fallbackAcc: fallbackAcc, now: now) {
            return .pinMark(event)
        }
        if config.packetParsers.gpsFix.enabled,
           let fix = decodeGpsFix(bytes, layout: config.packetParsers.gpsFix) {
            return .gpsFix(latitude: fix.lat, longitude: fix.lon, accuracyMeters: fix.acc)
        }
        return nil
    }

    private func decodeShotLike(
        _ bytes: [UInt8],
        layout: LinkProtocolConfig.PacketLayout,
        eventType: ShotEventType,
        fallbackLat: Double,
        fallbackLon: Double,
        fallbackAcc: Double,
        now: Date
    ) -> ShotEvent? {
        guard bytes.count >= layout.minLengthBytes else { return nil }
        guard matchesOpcode(bytes, offset: layout.opcodeOffset, expectedHex: layout.opcodeValueHex) else { return nil }

        let timestamp = decodeTimestamp(bytes, offset: layout.timestampOffset, format: layout.timestampFormat) ?? now
        let lat = decodeCoordinate(bytes, offset: layout.latitudeOffset, format: layout.latitudeFormat) ?? fallbackLat
        let lon = decodeCoordinate(bytes, offset: layout.longitudeOffset, format: layout.longitudeFormat) ?? fallbackLon
        let acc = decodeAccuracy(bytes, offset: layout.accuracyOffset, format: layout.accuracyFormat) ?? fallbackAcc
        let frame = decodeSensorFrame(bytes, offset: layout.sensorFrameOffset ?? -1, length: layout.sensorFrameLength ?? 0, format: layout.sensorFrameFormat ?? "")

        return ShotEvent(
            source: .linkGen2,
            clubId: nil,
            rawSensorFrame: frame,
            timestamp: timestamp,
            latitude: lat,
            longitude: lon,
            horizontalAccuracyMeters: acc,
            eventType: eventType
        )
    }

    private func decodeGpsFix(_ bytes: [UInt8], layout: LinkProtocolConfig.GpsLayout) -> (lat: Double, lon: Double, acc: Double)? {
        guard bytes.count >= layout.minLengthBytes else { return nil }
        guard matchesOpcode(bytes, offset: layout.opcodeOffset, expectedHex: layout.opcodeValueHex) else { return nil }
        guard let lat = decodeCoordinate(bytes, offset: layout.latitudeOffset, format: layout.latitudeFormat),
              let lon = decodeCoordinate(bytes, offset: layout.longitudeOffset, format: layout.longitudeFormat) else {
            return nil
        }
        let acc = decodeAccuracy(bytes, offset: layout.accuracyOffset, format: layout.accuracyFormat) ?? 5.0
        return (lat, lon, acc)
    }

    private func matchesOpcode(_ bytes: [UInt8], offset: Int, expectedHex: String) -> Bool {
        if offset < 0 || expectedHex.isEmpty { return true }
        guard let expected = HexCoding.data(from: expectedHex) else { return false }
        guard offset + expected.count <= bytes.count else { return false }
        return Array(bytes[offset..<(offset + expected.count)]) == Array(expected)
    }

    private func decodeTimestamp(_ bytes: [UInt8], offset: Int, format: String) -> Date? {
        guard offset >= 0 else { return nil }
        switch format {
        case "uint32_unix_s":
            guard let raw = readUInt32(bytes, offset: offset) else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(raw))
        default:
            return nil
        }
    }

    private func decodeCoordinate(_ bytes: [UInt8], offset: Int, format: String) -> Double? {
        guard offset >= 0 else { return nil }
        switch format {
        case "int32_e7":
            guard let raw = readInt32(bytes, offset: offset) else { return nil }
            return Double(raw) / 1e7
        case "float32":
            guard let raw = readUInt32(bytes, offset: offset) else { return nil }
            return Double(Float(bitPattern: raw))
        default:
            return nil
        }
    }

    private func decodeAccuracy(_ bytes: [UInt8], offset: Int, format: String) -> Double? {
        guard offset >= 0 else { return nil }
        switch format {
        case "uint16_dm":
            guard let raw = readUInt16(bytes, offset: offset) else { return nil }
            return Double(raw) / 10.0
        case "uint16_m":
            guard let raw = readUInt16(bytes, offset: offset) else { return nil }
            return Double(raw)
        default:
            return nil
        }
    }

    private func decodeSensorFrame(_ bytes: [UInt8], offset: Int, length: Int, format: String) -> String? {
        guard offset >= 0, length > 0, offset + length <= bytes.count else { return nil }
        let slice = bytes[offset..<(offset + length)]
        switch format {
        case "int8_symbols":
            let symbols = slice.map { Int(Int8(bitPattern: $0)) }
            return UltrasonicDecoder.formatSymbolsASCII(symbols)
        case "hex":
            return slice.map { String(format: "%02X", $0) }.joined(separator: " ")
        case "utf8":
            return String(bytes: slice, encoding: .utf8)
        default:
            return nil
        }
    }

    private func readUInt16(_ bytes: [UInt8], offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        if isLittleEndian {
            return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        } else {
            return (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
        }
    }

    private func readUInt32(_ bytes: [UInt8], offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        if isLittleEndian {
            return UInt32(bytes[offset]) |
                (UInt32(bytes[offset + 1]) << 8) |
                (UInt32(bytes[offset + 2]) << 16) |
                (UInt32(bytes[offset + 3]) << 24)
        } else {
            return (UInt32(bytes[offset]) << 24) |
                (UInt32(bytes[offset + 1]) << 16) |
                (UInt32(bytes[offset + 2]) << 8) |
                UInt32(bytes[offset + 3])
        }
    }

    private func readInt32(_ bytes: [UInt8], offset: Int) -> Int32? {
        guard let raw = readUInt32(bytes, offset: offset) else { return nil }
        return Int32(bitPattern: raw)
    }
}
