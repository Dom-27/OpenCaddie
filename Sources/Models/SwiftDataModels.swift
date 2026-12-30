import Foundation
import SwiftData

@Model
final class ClubRecord {
    @Attribute(.unique) var id: String
    var name: String
    var shortCode: String
    var category: String
    var loftDegrees: Double
    var nominalCarryYards: Double
    var isInBag: Bool
    var bagOrder: Int

    // Mapped Arccos Smart Sensor ultrasonic signature (OSSTagLab compatible)
    var restingSymbolsCSV: String?
    var restHz: Double?
    var wakeToneHz: Double?
    var hopOffsetHz: Double?
    var hopPeriodMs: Double?
    var hitSymbolsCSV: String? // Putter secondary frame
    var lastMappedAt: Date?

    init(
        id: String,
        name: String,
        shortCode: String,
        category: String,
        loftDegrees: Double,
        nominalCarryYards: Double,
        isInBag: Bool = true,
        bagOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.shortCode = shortCode
        self.category = category
        self.loftDegrees = loftDegrees
        self.nominalCarryYards = nominalCarryYards
        self.isInBag = isInBag
        self.bagOrder = bagOrder
    }

    var restingSymbols: [Int]? {
        guard let csv = restingSymbolsCSV, !csv.isEmpty else { return nil }
        let vals = csv.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return vals.count == TagProtocol.symbolsPerFrame ? vals : nil
    }

    var hitSymbols: [Int]? {
        guard let csv = hitSymbolsCSV, !csv.isEmpty else { return nil }
        let vals = csv.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return vals.count == TagProtocol.symbolsPerFrame ? vals : nil
    }

    var isMapped: Bool {
        restingSymbols != nil
    }

    var formattedSymbols: String {
        guard let restingSymbols else { return "Unmapped" }
        return UltrasonicDecoder.formatSymbols(restingSymbols)
    }

    static func defaultBag() -> [ClubRecord] {
        [
            ClubRecord(id: "driver", name: "Driver", shortCode: "DR", category: "Woods", loftDegrees: 10.5, nominalCarryYards: 245, bagOrder: 0),
            ClubRecord(id: "wood3", name: "3 Wood", shortCode: "3W", category: "Woods", loftDegrees: 15, nominalCarryYards: 220, bagOrder: 1),
            ClubRecord(id: "wood5", name: "5 Wood", shortCode: "5W", category: "Woods", loftDegrees: 18, nominalCarryYards: 205, bagOrder: 2),
            ClubRecord(id: "iron4", name: "4 Iron", shortCode: "4I", category: "Irons", loftDegrees: 22, nominalCarryYards: 190, bagOrder: 3),
            ClubRecord(id: "iron5", name: "5 Iron", shortCode: "5I", category: "Irons", loftDegrees: 25, nominalCarryYards: 180, bagOrder: 4),
            ClubRecord(id: "iron6", name: "6 Iron", shortCode: "6I", category: "Irons", loftDegrees: 28, nominalCarryYards: 170, bagOrder: 5),
            ClubRecord(id: "iron7", name: "7 Iron", shortCode: "7I", category: "Irons", loftDegrees: 31, nominalCarryYards: 160, bagOrder: 6),
            ClubRecord(id: "iron8", name: "8 Iron", shortCode: "8I", category: "Irons", loftDegrees: 35, nominalCarryYards: 148, bagOrder: 7),
            ClubRecord(id: "iron9", name: "9 Iron", shortCode: "9I", category: "Irons", loftDegrees: 40, nominalCarryYards: 136, bagOrder: 8),
            ClubRecord(id: "wedgePW", name: "Pitching Wedge", shortCode: "PW", category: "Wedges", loftDegrees: 45, nominalCarryYards: 122, bagOrder: 9),
            ClubRecord(id: "wedgeGW", name: "Gap Wedge", shortCode: "GW", category: "Wedges", loftDegrees: 50, nominalCarryYards: 108, bagOrder: 10),
            ClubRecord(id: "wedgeSW", name: "Sand Wedge", shortCode: "SW", category: "Wedges", loftDegrees: 56, nominalCarryYards: 92, bagOrder: 11),
            ClubRecord(id: "wedge60", name: "60° Wedge", shortCode: "LW", category: "Wedges", loftDegrees: 60, nominalCarryYards: 78, bagOrder: 12),
            ClubRecord(id: "putter", name: "Putter", shortCode: "PT", category: "Putter", loftDegrees: 3, nominalCarryYards: 0, bagOrder: 13)
        ]
    }
}

@Model
final class CourseRecord {
    @Attribute(.unique) var id: String
    var name: String
    var latitude: Double
    var longitude: Double
    var holeCount: Int
    var featureCount: Int
    var geoJSONFileName: String
    var updatedAt: Date

    init(
        id: String,
        name: String,
        latitude: Double,
        longitude: Double,
        holeCount: Int,
        featureCount: Int,
        geoJSONFileName: String,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.holeCount = holeCount
        self.featureCount = featureCount
        self.geoJSONFileName = geoJSONFileName
        self.updatedAt = updatedAt
    }
}

@Model
final class RoundRecord {
    @Attribute(.unique) var id: UUID
    var courseId: String?
    var courseName: String
    var startedAt: Date
    var endedAt: Date?
    var hardwareModeRaw: String
    var isCompleted: Bool
    var weatherSummary: String
    var holeParsCSV: String

    @Relationship(deleteRule: .cascade, inverse: \RecordedShotRecord.round)
    var shots: [RecordedShotRecord] = []

    @Relationship(deleteRule: .cascade, inverse: \PinMarkRecord.round)
    var pinMarks: [PinMarkRecord] = []

    init(
        id: UUID = UUID(),
        courseId: String? = nil,
        courseName: String,
        startedAt: Date = Date(),
        hardwareMode: HardwareMode = .phoneMic,
        holePars: [Int] = Array(repeating: 4, count: 18)
    ) {
        self.id = id
        self.courseId = courseId
        self.courseName = courseName
        self.startedAt = startedAt
        self.hardwareModeRaw = hardwareMode.rawValue
        self.isCompleted = false
        self.weatherSummary = ""
        self.holeParsCSV = holePars.map(String.init).joined(separator: ",")
    }

    var holePars: [Int] {
        get {
            let parsed = holeParsCSV.split(separator: ",").compactMap { Int($0) }
            if parsed.count >= 9 { return parsed }
            return Array(repeating: 4, count: 18)
        }
        set {
            holeParsCSV = newValue.map(String.init).joined(separator: ",")
        }
    }

    func par(forHole hole: Int) -> Int {
        let pars = holePars
        let idx = max(0, min(pars.count - 1, hole - 1))
        return pars[idx]
    }
}

@Model
final class RecordedShotRecord {
    @Attribute(.unique) var id: UUID
    var sourceRaw: String
    var eventTypeRaw: String
    var clubId: String?
    var rawSensorFrame: String?
    var timestamp: Date
    var latitude: Double
    var longitude: Double
    var horizontalAccuracyMeters: Double
    var holeNumber: Int
    var lieRaw: String
    var distanceYards: Double?
    var strokesGained: Double?
    var round: RoundRecord?

    init(
        from event: ShotEvent,
        holeNumber: Int,
        lie: LieType = .fairway
    ) {
        self.id = event.id
        self.sourceRaw = event.source.rawValue
        self.eventTypeRaw = event.eventType.rawValue
        self.clubId = event.clubId
        self.rawSensorFrame = event.rawSensorFrame
        self.timestamp = event.timestamp
        self.latitude = event.latitude
        self.longitude = event.longitude
        self.horizontalAccuracyMeters = event.horizontalAccuracyMeters
        self.holeNumber = holeNumber
        self.lieRaw = lie.rawValue
    }

    var source: ShotSource { ShotSource(rawValue: sourceRaw) ?? .manual }
    var eventType: ShotEventType { ShotEventType(rawValue: eventTypeRaw) ?? .shot }
    var lie: LieType {
        get { LieType(rawValue: lieRaw) ?? .fairway }
        set { lieRaw = newValue.rawValue }
    }

    func toShotEvent() -> ShotEvent {
        ShotEvent(
            id: id,
            source: source,
            clubId: clubId,
            rawSensorFrame: rawSensorFrame,
            timestamp: timestamp,
            latitude: latitude,
            longitude: longitude,
            horizontalAccuracyMeters: horizontalAccuracyMeters,
            eventType: eventType
        )
    }
}

@Model
final class PinMarkRecord {
    @Attribute(.unique) var id: UUID
    var holeNumber: Int
    var latitude: Double
    var longitude: Double
    var timestamp: Date
    var sourceRaw: String
    var round: RoundRecord?

    init(id: UUID = UUID(), holeNumber: Int, latitude: Double, longitude: Double, timestamp: Date = Date(), source: ShotSource = .manual) {
        self.id = id
        self.holeNumber = holeNumber
        self.latitude = latitude
        self.longitude = longitude
        self.timestamp = timestamp
        self.sourceRaw = source.rawValue
    }
}

// MARK: - OSSTagLab Codebook & Round JSON/CSV Export

enum CodebookIO {
    struct CodebookFile: Codable {
        var version: Int = 1
        var revision: Int = 1
        var clubs: [String: ClubEntry]
    }

    struct ClubEntry: Codable {
        var observations: [Observation]
    }

    struct Observation: Codable {
        var kind: String
        var at: String
        var device: String?
        var symbols: [Int]?
        var restHz: Double?
        var repeats: Int?
        var frames: Int?
        var role: String?
        var hz: Double?
        var offsetHz: Double?
        var periodMs: Double?
        var hops: Int?
    }

    static func exportJSON(clubs: [ClubRecord]) -> Data {
        let iso = ISO8601DateFormatter()
        var map: [String: ClubEntry] = [:]
        for club in clubs where club.isMapped {
            var obs: [Observation] = []
            let stamp = iso.string(from: club.lastMappedAt ?? Date())
            if let syms = club.restingSymbols, let rest = club.restHz {
                obs.append(Observation(kind: "frames", at: stamp, device: "OpenCaddie", symbols: syms, restHz: rest, repeats: 10, frames: 10))
            }
            if let hit = club.hitSymbols, let rest = club.restHz {
                obs.append(Observation(kind: "frames", at: stamp, device: "OpenCaddie", symbols: hit, restHz: rest, repeats: 6, frames: 6, role: "hit"))
            }
            if let wake = club.wakeToneHz {
                obs.append(Observation(kind: "tone", at: stamp, device: "OpenCaddie", hz: wake))
            }
            if let offset = club.hopOffsetHz, let period = club.hopPeriodMs {
                obs.append(Observation(kind: "hop", at: stamp, device: "OpenCaddie", restHz: (club.restHz ?? 17900) + 1000, offsetHz: offset, periodMs: period, hops: 10))
            }
            map[club.id] = ClubEntry(observations: obs)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? enc.encode(CodebookFile(clubs: map))) ?? Data()
    }

    static func importJSON(_ data: Data, into clubs: [ClubRecord]) throws -> Int {
        let decoded = try JSONDecoder().decode(CodebookFile.self, from: data)
        var updated = 0
        for (clubId, entry) in decoded.clubs {
            guard let club = clubs.first(where: { $0.id == clubId }) else { continue }
            var changed = false
            if let resting = entry.observations.last(where: { $0.kind == "frames" && $0.role == nil }),
               let syms = resting.symbols, syms.count == TagProtocol.symbolsPerFrame {
                club.restingSymbolsCSV = syms.map(String.init).joined(separator: ",")
                club.restHz = resting.restHz
                changed = true
            }
            if let hit = entry.observations.last(where: { $0.kind == "frames" && $0.role == "hit" }),
               let syms = hit.symbols, syms.count == TagProtocol.symbolsPerFrame {
                club.hitSymbolsCSV = syms.map(String.init).joined(separator: ",")
                changed = true
            }
            if let tone = entry.observations.last(where: { $0.kind == "tone" }) {
                club.wakeToneHz = tone.hz
                changed = true
            }
            if let hop = entry.observations.last(where: { $0.kind == "hop" }) {
                club.hopOffsetHz = hop.offsetHz
                club.hopPeriodMs = hop.periodMs
                changed = true
            }
            if changed {
                club.lastMappedAt = Date()
                updated += 1
            }
        }
        return updated
    }
}

enum RoundExportIO {
    struct RoundExportDTO: Codable {
        let id: UUID
        let courseName: String
        let startedAt: Date
        let endedAt: Date?
        let hardwareMode: String
        let weatherSummary: String
        let holePars: [Int]
        let shots: [ShotDTO]
    }

    struct ShotDTO: Codable {
        let id: UUID
        let holeNumber: Int
        let clubId: String?
        let source: String
        let eventType: String
        let lie: String
        let timestamp: Date
        let latitude: Double
        let longitude: Double
        let accuracyMeters: Double
        let rawSensorFrame: String?
        let distanceYards: Double?
        let strokesGained: Double?
    }

    static func exportJSON(round: RoundRecord) -> Data {
        let dto = RoundExportDTO(
            id: round.id,
            courseName: round.courseName,
            startedAt: round.startedAt,
            endedAt: round.endedAt,
            hardwareMode: round.hardwareModeRaw,
            weatherSummary: round.weatherSummary,
            holePars: round.holePars,
            shots: round.shots.sorted(by: { $0.timestamp < $1.timestamp }).map { s in
                ShotDTO(
                    id: s.id,
                    holeNumber: s.holeNumber,
                    clubId: s.clubId,
                    source: s.sourceRaw,
                    eventType: s.eventTypeRaw,
                    lie: s.lieRaw,
                    timestamp: s.timestamp,
                    latitude: s.latitude,
                    longitude: s.longitude,
                    accuracyMeters: s.horizontalAccuracyMeters,
                    rawSensorFrame: s.rawSensorFrame,
                    distanceYards: s.distanceYards,
                    strokesGained: s.strokesGained
                )
            }
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return (try? enc.encode(dto)) ?? Data()
    }

    static func exportCSV(round: RoundRecord) -> String {
        var lines = ["timestamp,hole,club,source,type,lie,latitude,longitude,accuracy_m,distance_yd,strokes_gained,sensor_frame"]
        let iso = ISO8601DateFormatter()
        for s in round.shots.sorted(by: { $0.timestamp < $1.timestamp }) {
            let dist = s.distanceYards.map { String(format: "%.1f", $0) } ?? ""
            let sg = s.strokesGained.map { String(format: "%.2f", $0) } ?? ""
            let frame = (s.rawSensorFrame ?? "").replacingOccurrences(of: ",", with: " ")
            lines.append("\(iso.string(from: s.timestamp)),\(s.holeNumber),\(s.clubId ?? ""),\(s.sourceRaw),\(s.eventTypeRaw),\(s.lieRaw),\(s.latitude),\(s.longitude),\(String(format: "%.1f", s.horizontalAccuracyMeters)),\(dist),\(sg),\"\(frame)\"")
        }
        return lines.joined(separator: "\n")
    }
}
