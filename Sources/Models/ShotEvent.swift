import Foundation

enum ShotSource: String, Codable, CaseIterable, Identifiable {
    case phoneMic
    case linkGen2
    case manual

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .phoneMic: return "iPhone Mic"
        case .linkGen2: return "Link Gen 2"
        case .manual: return "Manual"
        }
    }

    var systemImage: String {
        switch self {
        case .phoneMic: return "waveform.badge.mic"
        case .linkGen2: return "antenna.radiowaves.left.and.right"
        case .manual: return "hand.tap"
        }
    }
}

enum ShotEventType: String, Codable, CaseIterable, Identifiable {
    case shot
    case pinMark
    case penalty

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .shot: return "Shot"
        case .pinMark: return "Pin Mark"
        case .penalty: return "Penalty"
        }
    }
}

enum HardwareMode: String, Codable, CaseIterable, Identifiable {
    case phoneMic
    case linkGen2
    case manual

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .phoneMic: return "iPhone Mic (17–20 kHz)"
        case .linkGen2: return "Arccos Link Gen 2 (BLE)"
        case .manual: return "Manual Only"
        }
    }

    var shortName: String {
        switch self {
        case .phoneMic: return "Mic"
        case .linkGen2: return "Link 2"
        case .manual: return "Manual"
        }
    }
}

enum LieType: String, Codable, CaseIterable, Identifiable {
    case tee
    case fairway
    case rough
    case sand
    case recovery
    case green

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tee: return "Tee"
        case .fairway: return "Fairway"
        case .rough: return "Rough"
        case .sand: return "Bunker"
        case .recovery: return "Recovery"
        case .green: return "Green"
        }
    }
}

/// Unified shot event emitted by AudioShotProvider, BleLinkProvider, and manual actions.
struct ShotEvent: Codable, Identifiable, Equatable {
    let id: UUID
    let source: ShotSource
    let clubId: String?
    let rawSensorFrame: String?
    let timestamp: Date
    let latitude: Double
    let longitude: Double
    let horizontalAccuracyMeters: Double
    let eventType: ShotEventType

    init(
        id: UUID = UUID(),
        source: ShotSource,
        clubId: String? = nil,
        rawSensorFrame: String? = nil,
        timestamp: Date = Date(),
        latitude: Double,
        longitude: Double,
        horizontalAccuracyMeters: Double = 0,
        eventType: ShotEventType = .shot
    ) {
        self.id = id
        self.source = source
        self.clubId = clubId
        self.rawSensorFrame = rawSensorFrame
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracyMeters = horizontalAccuracyMeters
        self.eventType = eventType
    }
}

/// Common interface implemented by both hardware shot-detection providers.
protocol ShotEventProvider: AnyObject {
    var source: ShotSource { get }
    var isActive: Bool { get }
    var statusMessage: String { get }
    var onShotEvent: ((ShotEvent) -> Void)? { get set }
    func start()
    func stop()
}
