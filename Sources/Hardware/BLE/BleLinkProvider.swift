import Foundation
import CoreBluetooth
import CoreLocation
import Combine

/// Pluggable CoreBluetooth driver for the Arccos Link Gen 2 wearable (FCC ID 2ACQZ-L1).
/// Driven by Resources/link_gen2_protocol.json with CBCentralManager state restoration.
final class BleLinkProvider: NSObject, ObservableObject, ShotEventProvider {
    let source: ShotSource = .linkGen2

    @Published private(set) var isActive: Bool = false
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var bluetoothState: CBManagerState = .unknown
    @Published private(set) var statusMessage: String = "Link Gen 2 idle"
    @Published private(set) var connectedDeviceName: String?
    @Published private(set) var batteryPercent: Int?
    @Published private(set) var firmwareRevision: String?
    @Published private(set) var lastGpsFix: CLLocation?
    @Published private(set) var recentPackets: [BlePacketLogEntry] = []
    @Published private(set) var protocolConfig: LinkProtocolConfig

    var onShotEvent: ((ShotEvent) -> Void)?
    var locationProvider: (() -> CLLocation?)?

    private var centralManager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var commandCharacteristic: CBCharacteristic?
    private var parser: LinkPacketParser
    private let maxPacketLog = 120

    override init() {
        let config = LinkProtocolConfig.loadBundled()
        self.protocolConfig = config
        self.parser = LinkPacketParser(config: config)
        super.init()
    }

    func reloadConfig(_ config: LinkProtocolConfig) {
        self.protocolConfig = config
        self.parser = LinkPacketParser(config: config)
        statusMessage = "Loaded protocol v\(config.schemaVersion) (\(config.status))"
    }

    func start() {
        isActive = true
        if centralManager == nil {
            centralManager = CBCentralManager(
                delegate: self,
                queue: .main,
                options: [
                    CBCentralManagerOptionShowPowerAlertKey: true,
                    CBCentralManagerOptionRestoreIdentifierKey: protocolConfig.restoreIdentifier
                ]
            )
        } else if centralManager?.state == .poweredOn {
            beginScanning()
        }
    }

    func stop() {
        isActive = false
        centralManager?.stopScan()
        if let peripheral {
            centralManager?.cancelPeripheralConnection(peripheral)
        }
        isConnected = false
        connectedDeviceName = nil
        statusMessage = "Link Gen 2 stopped"
    }

    func sendCommand(hex: String) {
        guard let peripheral, let characteristic = commandCharacteristic,
              let data = HexCoding.data(from: hex) else {
            statusMessage = "Cannot send command (not connected or invalid hex)"
            return
        }
        let writeType: CBCharacteristicWriteType = characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(data, for: characteristic, type: writeType)
        appendPacketLog(direction: "TX", characteristicUUID: characteristic.uuid.uuidString, data: data, note: "Command")
    }

    func sendSyncCommand() {
        guard !protocolConfig.commands.syncPacketsHex.isEmpty else {
            statusMessage = "No sync command configured yet — capture via BLE Inspector"
            return
        }
        sendCommand(hex: protocolConfig.commands.syncPacketsHex)
    }

    func sendPinMarkFromApp() {
        let loc = lastGpsFix ?? locationProvider?()
        let event = ShotEvent(
            source: .linkGen2,
            clubId: nil,
            rawSensorFrame: nil,
            timestamp: Date(),
            latitude: loc?.coordinate.latitude ?? 0,
            longitude: loc?.coordinate.longitude ?? 0,
            horizontalAccuracyMeters: loc?.horizontalAccuracy ?? -1,
            eventType: .pinMark
        )
        onShotEvent?(event)
    }

    private func beginScanning() {
        guard let central = centralManager, central.state == .poweredOn else { return }
        statusMessage = "Scanning for Arccos Link Gen 2..."

        var serviceUUIDs: [CBUUID] = []
        if !protocolConfig.primaryServiceUUID.isEmpty {
            serviceUUIDs.append(CBUUID(string: protocolConfig.primaryServiceUUID))
        }
        // When protocol UUIDs are not yet finalized, scan all peripherals and filter by name/services.
        central.scanForPeripherals(
            withServices: serviceUUIDs.isEmpty ? nil : serviceUUIDs,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    private func matchesLinkHints(peripheral: CBPeripheral, advertisementData: [String: Any]) -> Bool {
        let name = (peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? "").lowercased()
        if protocolConfig.scanHints.nameSubstrings.contains(where: { name.contains($0.lowercased()) }) {
            return true
        }
        if let advServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            let hintSet = Set(protocolConfig.scanHints.serviceUUIDs.map { $0.uppercased() })
            if advServices.contains(where: { hintSet.contains($0.uuidString.uppercased()) }) {
                return true
            }
        }
        return false
    }

    private func appendPacketLog(direction: String, characteristicUUID: String, data: Data, note: String = "") {
        let entry = BlePacketLogEntry(
            timestamp: Date(),
            direction: direction,
            characteristicUUID: characteristicUUID,
            hex: HexCoding.hexString(from: data),
            byteCount: data.count,
            note: note
        )
        recentPackets.insert(entry, at: 0)
        if recentPackets.count > maxPacketLog {
            recentPackets.removeLast(recentPackets.count - maxPacketLog)
        }
    }
}

extension BleLinkProvider: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothState = central.state
        switch central.state {
        case .poweredOn:
            if isActive { beginScanning() }
        case .poweredOff:
            isConnected = false
            statusMessage = "Bluetooth is turned off"
        case .unauthorized:
            statusMessage = "Bluetooth permission denied"
        default:
            statusMessage = "Bluetooth unavailable"
        }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
           let restored = peripherals.first {
            peripheral = restored
            restored.delegate = self
            connectedDeviceName = restored.name
            isConnected = restored.state == .connected
            statusMessage = "Restored Link Gen 2 session"
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard matchesLinkHints(peripheral: peripheral, advertisementData: advertisementData) else { return }
        self.peripheral = peripheral
        peripheral.delegate = self
        central.stopScan()
        connectedDeviceName = peripheral.name ?? "Arccos Link"
        statusMessage = "Connecting to \(connectedDeviceName ?? "Link Gen 2")..."
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        isConnected = true
        connectedDeviceName = peripheral.name ?? "Arccos Link"
        statusMessage = "Connected to \(connectedDeviceName ?? "Link Gen 2")"
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        isConnected = false
        statusMessage = "Connect failed: \(error?.localizedDescription ?? "unknown")"
        if isActive { beginScanning() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        isConnected = false
        commandCharacteristic = nil
        statusMessage = "Disconnected from Link Gen 2"
        if isActive && protocolConfig.autoConnect {
            beginScanning()
        }
    }
}

extension BleLinkProvider: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services else { return }
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let characteristics = service.characteristics else { return }
        let chars = protocolConfig.characteristics
        let subscribeSet = Set([
            chars.shotNotifyUUID,
            chars.pinButtonNotifyUUID,
            chars.gpsNotifyUUID,
            chars.statusNotifyUUID
        ].filter { !$0.isEmpty }.map { $0.uppercased() })

        for ch in characteristics {
            let uuid = ch.uuid.uuidString.uppercased()
            if !chars.commandWriteUUID.isEmpty && uuid == chars.commandWriteUUID.uppercased() {
                commandCharacteristic = ch
            }
            if uuid == chars.batteryLevelUUID.uppercased() || uuid == chars.firmwareRevisionUUID.uppercased() {
                peripheral.readValue(for: ch)
            }
            if ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
                if subscribeSet.isEmpty || subscribeSet.contains(uuid) {
                    peripheral.setNotifyValue(true, for: ch)
                }
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        let uuid = characteristic.uuid.uuidString.uppercased()

        if uuid == protocolConfig.characteristics.batteryLevelUUID.uppercased(), let first = data.first {
            batteryPercent = Int(first)
            return
        }
        if uuid == protocolConfig.characteristics.firmwareRevisionUUID.uppercased(),
           let str = String(data: data, encoding: .utf8) {
            firmwareRevision = str
            return
        }

        let loc = lastGpsFix ?? locationProvider?()
        let decoded = parser.parse(
            data: data,
            fallbackLat: loc?.coordinate.latitude ?? 0,
            fallbackLon: loc?.coordinate.longitude ?? 0,
            fallbackAcc: loc?.horizontalAccuracy ?? -1
        )

        var note = protocolConfig.isConfiguredForShotParsing ? "Unmatched" : "Raw (awaiting Phase 2 parser)"
        if let decoded {
            switch decoded {
            case .shot(let event):
                note = "Shot"
                onShotEvent?(event)
            case .pinMark(let event):
                note = "Pin Mark"
                onShotEvent?(event)
            case .gpsFix(let lat, let lon, let acc):
                note = String(format: "GPS %.5f, %.5f", lat, lon)
                lastGpsFix = CLLocation(
                    coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                    altitude: 0,
                    horizontalAccuracy: acc,
                    verticalAccuracy: -1,
                    timestamp: Date()
                )
            }
        }
        appendPacketLog(direction: "RX", characteristicUUID: uuid, data: data, note: note)
    }
}
