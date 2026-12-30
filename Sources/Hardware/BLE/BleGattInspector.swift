import Foundation
import CoreBluetooth
import Combine

struct BlePacketLogEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let timestamp: Date
    let direction: String
    let characteristicUUID: String
    let hex: String
    let byteCount: Int
    let note: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        direction: String,
        characteristicUUID: String,
        hex: String,
        byteCount: Int,
        note: String = ""
    ) {
        self.id = id
        self.timestamp = timestamp
        self.direction = direction
        self.characteristicUUID = characteristicUUID
        self.hex = hex
        self.byteCount = byteCount
        self.note = note
    }
}

struct DiscoveredPeripheralInfo: Identifiable {
    let id: UUID
    let peripheral: CBPeripheral
    var name: String
    var rssi: Int
    var serviceUUIDs: [String]
    var manufacturerDataHex: String
    var isLikelyArccos: Bool
    var lastSeen: Date
}

struct GattDescriptorInfo: Codable, Identifiable {
    var id: String { uuid }
    let uuid: String
    let valueHex: String?
}

struct GattCharacteristicInfo: Codable, Identifiable {
    var id: String { uuid }
    let uuid: String
    let serviceUUID: String
    let properties: [String]
    var isNotifying: Bool
    var lastValueHex: String?
    var lastValueUTF8: String?
    var descriptors: [GattDescriptorInfo]
}

struct GattServiceInfo: Codable, Identifiable {
    var id: String { uuid }
    let uuid: String
    let label: String
    var characteristics: [GattCharacteristicInfo]
}

struct GattCaptureReport: Codable {
    let capturedAt: Date
    let platform: String
    let deviceName: String
    let deviceIdentifier: String
    let services: [GattServiceInfo]
    let packets: [BlePacketLogEntry]
    let userMarkers: [UserMarker]

    struct UserMarker: Codable {
        let timestamp: Date
        let label: String
    }
}

/// Interactive BLE GATT Inspector & Packet Logger built directly into the iOS app.
/// Scans nearby peripherals, enumerates Services/Characteristics/Descriptors,
/// subscribes to notifications, writes test hex payloads, and exports JSON reports.
final class BleGattInspector: NSObject, ObservableObject {
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var statusMessage: String = "Ready to scan"
    @Published private(set) var peripherals: [DiscoveredPeripheralInfo] = []
    @Published private(set) var connectedInfo: DiscoveredPeripheralInfo?
    @Published private(set) var services: [GattServiceInfo] = []
    @Published private(set) var packets: [BlePacketLogEntry] = []
    @Published private(set) var userMarkers: [GattCaptureReport.UserMarker] = []

    private var centralManager: CBCentralManager?
    private var activePeripheral: CBPeripheral?
    private var characteristicMap: [String: CBCharacteristic] = [:]
    private let config = LinkProtocolConfig.loadBundled()

    func startScan() {
        peripherals.removeAll()
        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: .main)
        }
        isScanning = true
        statusMessage = "Scanning all nearby BLE devices..."
        if centralManager?.state == .poweredOn {
            centralManager?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
    }

    func stopScan() {
        isScanning = false
        centralManager?.stopScan()
        if !isConnected {
            statusMessage = "Scan stopped (\(peripherals.count) devices)"
        }
    }

    func connect(to info: DiscoveredPeripheralInfo) {
        stopScan()
        services.removeAll()
        characteristicMap.removeAll()
        connectedInfo = info
        activePeripheral = info.peripheral
        info.peripheral.delegate = self
        statusMessage = "Connecting to \(info.name)..."
        centralManager?.connect(info.peripheral, options: nil)
    }

    func disconnect() {
        if let activePeripheral {
            centralManager?.cancelPeripheralConnection(activePeripheral)
        }
        isConnected = false
        connectedInfo = nil
        statusMessage = "Disconnected"
    }

    func read(characteristicUUID: String) {
        guard let peripheral = activePeripheral, let ch = characteristicMap[characteristicUUID] else { return }
        peripheral.readValue(for: ch)
    }

    func setNotify(_ enabled: Bool, characteristicUUID: String) {
        guard let peripheral = activePeripheral, let ch = characteristicMap[characteristicUUID] else { return }
        peripheral.setNotifyValue(enabled, for: ch)
    }

    func subscribeAllNotify() {
        guard let peripheral = activePeripheral else { return }
        var count = 0
        for ch in characteristicMap.values {
            if ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: ch)
                count += 1
            }
        }
        statusMessage = "Subscribed to \(count) notify/indicate characteristics"
    }

    func writeHex(_ hex: String, to characteristicUUID: String) {
        guard let peripheral = activePeripheral,
              let ch = characteristicMap[characteristicUUID],
              let data = HexCoding.data(from: hex) else {
            statusMessage = "Invalid hex payload or characteristic"
            return
        }
        let type: CBCharacteristicWriteType = ch.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(data, for: ch, type: type)
        packets.insert(
            BlePacketLogEntry(
                direction: "TX",
                characteristicUUID: characteristicUUID,
                hex: HexCoding.hexString(from: data),
                byteCount: data.count,
                note: type == .withResponse ? "Write w/resp" : "Write no-resp"
            ),
            at: 0
        )
    }

    func addMarker(_ label: String) {
        let marker = GattCaptureReport.UserMarker(timestamp: Date(), label: label)
        userMarkers.append(marker)
        packets.insert(
            BlePacketLogEntry(
                direction: "MARK",
                characteristicUUID: "-",
                hex: "-",
                byteCount: 0,
                note: label
            ),
            at: 0
        )
    }

    func clearLog() {
        packets.removeAll()
        userMarkers.removeAll()
    }

    func exportReportJSON() -> Data {
        let report = GattCaptureReport(
            capturedAt: Date(),
            platform: "iOS",
            deviceName: connectedInfo?.name ?? "Unknown",
            deviceIdentifier: connectedInfo?.id.uuidString ?? "-",
            services: services,
            packets: packets.reversed(),
            userMarkers: userMarkers
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(report)) ?? Data()
    }

    func exportReportURL() -> URL? {
        let data = exportReportJSON()
        guard !data.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("link_gen2_capture_\(stamp).json")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private func propertyNames(_ props: CBCharacteristicProperties) -> [String] {
        var names: [String] = []
        if props.contains(.broadcast) { names.append("broadcast") }
        if props.contains(.read) { names.append("read") }
        if props.contains(.writeWithoutResponse) { names.append("writeWithoutResponse") }
        if props.contains(.write) { names.append("write") }
        if props.contains(.notify) { names.append("notify") }
        if props.contains(.indicate) { names.append("indicate") }
        if props.contains(.authenticatedSignedWrites) { names.append("signedWrite") }
        return names
    }

    private func serviceLabel(_ uuid: String) -> String {
        let key = uuid.uppercased()
        if let label = config.scanHints.knownNordicServices[key] { return label }
        if key == "1800" { return "Generic Access" }
        if key == "1801" { return "Generic Attribute" }
        if key == "180A" { return "Device Information" }
        if key == "180F" { return "Battery Service" }
        if key == "FE59" { return "Nordic Secure DFU" }
        return "Custom Service"
    }

    private func updateCharacteristic(uuid: String, mutate: (inout GattCharacteristicInfo) -> Void) {
        for sIdx in services.indices {
            if let cIdx = services[sIdx].characteristics.firstIndex(where: { $0.uuid == uuid }) {
                mutate(&services[sIdx].characteristics[cIdx])
                return
            }
        }
    }
}

extension BleGattInspector: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn && isScanning {
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        } else if central.state != .poweredOn {
            statusMessage = "Bluetooth state: \(central.state.rawValue)"
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? "Unnamed"
        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map { $0.uuidString }
        let mfgData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let mfgHex = mfgData.map { HexCoding.hexString(from: $0) } ?? ""

        let lower = name.lowercased()
        let hintServices = Set(config.scanHints.serviceUUIDs.map { $0.uppercased() })
        let likely = config.scanHints.nameSubstrings.contains(where: { lower.contains($0.lowercased()) }) ||
            serviceUUIDs.contains(where: { hintServices.contains($0.uppercased()) })

        let entry = DiscoveredPeripheralInfo(
            id: peripheral.identifier,
            peripheral: peripheral,
            name: name,
            rssi: RSSI.intValue,
            serviceUUIDs: serviceUUIDs,
            manufacturerDataHex: mfgHex,
            isLikelyArccos: likely,
            lastSeen: Date()
        )

        if let idx = peripherals.firstIndex(where: { $0.id == peripheral.identifier }) {
            peripherals[idx] = entry
        } else {
            peripherals.append(entry)
        }
        peripherals.sort { a, b in
            if a.isLikelyArccos != b.isLikelyArccos { return a.isLikelyArccos && !b.isLikelyArccos }
            return a.rssi > b.rssi
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        isConnected = true
        statusMessage = "Connected — discovering GATT services..."
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        isConnected = false
        statusMessage = "Connection failed: \(error?.localizedDescription ?? "unknown")"
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        isConnected = false
        statusMessage = "Disconnected"
    }
}

extension BleGattInspector: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let cbServices = peripheral.services else {
            statusMessage = "Service discovery error: \(error?.localizedDescription ?? "none")"
            return
        }
        services = cbServices.map {
            GattServiceInfo(uuid: $0.uuid.uuidString, label: serviceLabel($0.uuid.uuidString), characteristics: [])
        }
        for s in cbServices {
            peripheral.discoverCharacteristics(nil, for: s)
        }
        statusMessage = "Found \(cbServices.count) services"
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let cbChars = service.characteristics else { return }
        let sUUID = service.uuid.uuidString
        guard let sIdx = services.firstIndex(where: { $0.uuid == sUUID }) else { return }

        var infos: [GattCharacteristicInfo] = []
        for ch in cbChars {
            let uuid = ch.uuid.uuidString
            characteristicMap[uuid] = ch
            infos.append(GattCharacteristicInfo(
                uuid: uuid,
                serviceUUID: sUUID,
                properties: propertyNames(ch.properties),
                isNotifying: ch.isNotifying,
                lastValueHex: nil,
                lastValueUTF8: nil,
                descriptors: []
            ))
            peripheral.discoverDescriptors(for: ch)
        }
        services[sIdx].characteristics = infos
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverDescriptorsFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let descs = characteristic.descriptors else { return }
        updateCharacteristic(uuid: characteristic.uuid.uuidString) { info in
            info.descriptors = descs.map { d in
                let data = d.value as? Data
                return GattDescriptorInfo(uuid: d.uuid.uuidString, valueHex: data.map { HexCoding.hexString(from: $0) })
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        updateCharacteristic(uuid: characteristic.uuid.uuidString) { info in
            info.isNotifying = characteristic.isNotifying
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        let uuid = characteristic.uuid.uuidString
        let hex = HexCoding.hexString(from: data)
        let utf8 = String(data: data, encoding: .utf8)
        updateCharacteristic(uuid: uuid) { info in
            info.lastValueHex = hex
            info.lastValueUTF8 = utf8
        }
        packets.insert(
            BlePacketLogEntry(
                direction: "RX",
                characteristicUUID: uuid,
                hex: hex,
                byteCount: data.count,
                note: utf8.flatMap { $0.allSatisfy({ $0.isASCII && !$0.isNewline }) ? $0 : nil } ?? ""
            ),
            at: 0
        )
    }
}
