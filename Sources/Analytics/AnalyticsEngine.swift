import Foundation

struct ClubDistanceStats: Identifiable, Equatable {
    var id: String { clubId }
    let clubId: String
    let name: String
    let shortCode: String
    let shotCount: Int
    let smartYards: Double
    let averageYards: Double
    let minYards: Double
    let maxYards: Double
}

struct StrokesGainedBreakdown: Equatable {
    let offTheTee: Double
    let approach: Double
    let shortGame: Double
    let putting: Double

    var total: Double {
        offTheTee + approach + shortGame + putting
    }
}

struct RoundAnalyticsSummary: Equatable {
    let totalScore: Int
    let totalPar: Int
    let scoreToPar: Int
    let holesPlayed: Int
    let totalPutts: Int
    let penalties: Int
    let fairwaysHit: Int
    let fairwaysPossible: Int
    let greensInRegulation: Int
    let strokesGained: StrokesGainedBreakdown

    var firPercent: Double {
        fairwaysPossible > 0 ? (Double(fairwaysHit) / Double(fairwaysPossible)) * 100 : 0
    }

    var girPercent: Double {
        holesPlayed > 0 ? (Double(greensInRegulation) / Double(holesPlayed)) * 100 : 0
    }
}

/// Complete Arccos-style analytics engine: Strokes Gained (OTT/APP/ARG/PUTT),
/// Smart Distance per club, round stats (FIR/GIR/Putts), and club caddy recommendation.
enum AnalyticsEngine {
    // Baseline expected strokes to hole out (PGA Tour reference curves).
    private static let teeTable: [(Double, Double)] = [
        (100, 2.92), (150, 2.99), (200, 3.12), (250, 3.45), (300, 3.71),
        (350, 3.90), (400, 3.99), (450, 4.17), (500, 4.41), (550, 4.65), (600, 4.85)
    ]
    private static let fairwayTable: [(Double, Double)] = [
        (20, 2.40), (40, 2.60), (60, 2.70), (80, 2.75), (100, 2.80),
        (125, 2.86), (150, 2.98), (175, 3.08), (200, 3.19), (250, 3.45), (300, 3.71)
    ]
    private static let roughTable: [(Double, Double)] = [
        (20, 2.59), (40, 2.78), (60, 2.91), (80, 2.96), (100, 3.02),
        (125, 3.11), (150, 3.23), (175, 3.34), (200, 3.46), (250, 3.70), (300, 3.94)
    ]
    private static let sandTable: [(Double, Double)] = [
        (10, 2.43), (20, 2.53), (40, 2.82), (60, 3.15), (100, 3.23), (150, 3.40), (200, 3.62)
    ]
    private static let recoveryTable: [(Double, Double)] = [
        (50, 3.45), (100, 3.68), (150, 3.80), (200, 3.92), (250, 4.12)
    ]
    // Green table distances in FEET.
    private static let greenFeetTable: [(Double, Double)] = [
        (1, 1.00), (3, 1.04), (5, 1.23), (8, 1.50), (10, 1.61), (15, 1.78),
        (20, 1.87), (30, 1.98), (40, 2.06), (50, 2.14), (60, 2.21), (90, 2.40)
    ]

    static func expectedStrokes(lie: LieType, distanceYards: Double) -> Double {
        let d = max(0, distanceYards)
        if d <= 0.1 { return 0 }
        switch lie {
        case .tee: return interpolate(teeTable, x: d)
        case .fairway: return interpolate(fairwayTable, x: d)
        case .rough: return interpolate(roughTable, x: d)
        case .sand: return interpolate(sandTable, x: d)
        case .recovery: return interpolate(recoveryTable, x: d)
        case .green: return interpolate(greenFeetTable, x: d * 3.0)
        }
    }

    static func strokesGained(
        startLie: LieType,
        startDistanceYards: Double,
        endLie: LieType?,
        endDistanceYards: Double
    ) -> Double {
        let startExpected = expectedStrokes(lie: startLie, distanceYards: startDistanceYards)
        let endExpected = endLie.map { expectedStrokes(lie: $0, distanceYards: endDistanceYards) } ?? 0
        return startExpected - endExpected - 1.0
    }

    /// Recomputes shot-to-shot distances and per-shot Strokes Gained for a round.
    static func recomputeMetrics(for round: RoundRecord) {
        let shotsByHole = Dictionary(grouping: round.shots, by: \.holeNumber)
        let pinsByHole = Dictionary(grouping: round.pinMarks, by: \.holeNumber)

        for (hole, holeShotsRaw) in shotsByHole {
            let shots = holeShotsRaw.sorted { $0.timestamp < $1.timestamp }
            let pin = pinsByHole[hole]?.sorted(by: { $0.timestamp > $1.timestamp }).first

            for i in 0..<shots.count {
                let current = shots[i]
                if current.eventType == .penalty {
                    current.distanceYards = 0
                    current.strokesGained = -1.0
                    continue
                }
                guard current.latitude != 0 || current.longitude != 0 else {
                    current.distanceYards = nil
                    current.strokesGained = nil
                    continue
                }

                let nextShot = (i + 1 < shots.count) ? shots[i + 1] : nil
                let nextCoord: GeoCoordinate?
                if let ns = nextShot, ns.eventType != .penalty, (ns.latitude != 0 || ns.longitude != 0) {
                    nextCoord = GeoCoordinate(latitude: ns.latitude, longitude: ns.longitude)
                } else if let pin {
                    nextCoord = GeoCoordinate(latitude: pin.latitude, longitude: pin.longitude)
                } else {
                    nextCoord = nil
                }

                let currCoord = GeoCoordinate(latitude: current.latitude, longitude: current.longitude)
                if let nc = nextCoord {
                    current.distanceYards = currCoord.distanceYards(to: nc)
                } else {
                    current.distanceYards = nil
                }

                if let pin {
                    let pinCoord = GeoCoordinate(latitude: pin.latitude, longitude: pin.longitude)
                    let startDist = currCoord.distanceYards(to: pinCoord)
                    if let ns = nextShot, ns.eventType != .penalty, (ns.latitude != 0 || ns.longitude != 0) {
                        let endDist = GeoCoordinate(latitude: ns.latitude, longitude: ns.longitude).distanceYards(to: pinCoord)
                        current.strokesGained = strokesGained(
                            startLie: current.lie,
                            startDistanceYards: startDist,
                            endLie: ns.lie,
                            endDistanceYards: endDist
                        )
                    } else {
                        current.strokesGained = strokesGained(
                            startLie: current.lie,
                            startDistanceYards: startDist,
                            endLie: nil,
                            endDistanceYards: 0
                        )
                    }
                } else {
                    current.strokesGained = nil
                }
            }
        }
    }

    static func summarize(round: RoundRecord) -> RoundAnalyticsSummary {
        recomputeMetrics(for: round)
        let shotsByHole = Dictionary(grouping: round.shots, by: \.holeNumber)
        let holesPlayed = shotsByHole.keys.count
        var totalScore = 0
        var totalPar = 0
        var totalPutts = 0
        var penalties = 0
        var fairwaysHit = 0
        var fairwaysPossible = 0
        var gir = 0

        var sgOTT = 0.0
        var sgAPP = 0.0
        var sgARG = 0.0
        var sgPUTT = 0.0

        for (hole, shotsRaw) in shotsByHole {
            let shots = shotsRaw.sorted { $0.timestamp < $1.timestamp }
            let par = round.par(forHole: hole)
            totalPar += par
            totalScore += shots.count

            let holePutts = shots.filter { $0.clubId == "putter" || $0.lie == .green }.count
            totalPutts += holePutts
            penalties += shots.filter { $0.eventType == .penalty }.count

            if par >= 4 && shots.count >= 2 {
                fairwaysPossible += 1
                if shots[1].lie == .fairway { fairwaysHit += 1 }
            }

            let strokesBeforeGreen = shots.firstIndex(where: { $0.lie == .green || $0.clubId == "putter" }) ?? shots.count
            if strokesBeforeGreen <= max(1, par - 2) {
                gir += 1
            }

            for (idx, shot) in shots.enumerated() {
                guard let sg = shot.strokesGained else { continue }
                if shot.lie == .green || shot.clubId == "putter" {
                    sgPUTT += sg
                } else if idx == 0 && par >= 4 {
                    sgOTT += sg
                } else if (shot.distanceYards ?? 100) <= 50 {
                    sgARG += sg
                } else {
                    sgAPP += sg
                }
            }
        }

        return RoundAnalyticsSummary(
            totalScore: totalScore,
            totalPar: totalPar,
            scoreToPar: totalScore - totalPar,
            holesPlayed: holesPlayed,
            totalPutts: totalPutts,
            penalties: penalties,
            fairwaysHit: fairwaysHit,
            fairwaysPossible: fairwaysPossible,
            greensInRegulation: gir,
            strokesGained: StrokesGainedBreakdown(
                offTheTee: sgOTT,
                approach: sgAPP,
                shortGame: sgARG,
                putting: sgPUTT
            )
        )
    }

    /// Computes Arccos-style Smart Distance per club by trimming extreme outliers.
    static func clubDistances(clubs: [ClubRecord], rounds: [RoundRecord]) -> [ClubDistanceStats] {
        var distancesByClub: [String: [Double]] = [:]
        for round in rounds {
            for shot in round.shots where shot.eventType == .shot {
                guard let cid = shot.clubId, cid != "putter",
                      let dist = shot.distanceYards, dist >= 10 && dist <= 400 else { continue }
                distancesByClub[cid, default: []].append(dist)
            }
        }

        return clubs.sorted(by: { $0.bagOrder < $1.bagOrder }).compactMap { club in
            if club.id == "putter" { return nil }
            let vals = (distancesByClub[club.id] ?? []).sorted()
            if vals.isEmpty {
                return ClubDistanceStats(
                    clubId: club.id,
                    name: club.name,
                    shortCode: club.shortCode,
                    shotCount: 0,
                    smartYards: club.nominalCarryYards,
                    averageYards: club.nominalCarryYards,
                    minYards: club.nominalCarryYards,
                    maxYards: club.nominalCarryYards
                )
            }
            let avg = vals.reduce(0, +) / Double(vals.count)
            // Trim bottom 20% and top 15% when enough samples exist (matches Arccos Smart Distance).
            let smart: Double
            if vals.count >= 5 {
                let lo = Int(floor(Double(vals.count) * 0.2))
                let hi = max(lo + 1, Int(ceil(Double(vals.count) * 0.85)))
                let slice = vals[lo..<min(hi, vals.count)]
                smart = slice.reduce(0, +) / Double(slice.count)
            } else {
                smart = avg
            }
            return ClubDistanceStats(
                clubId: club.id,
                name: club.name,
                shortCode: club.shortCode,
                shotCount: vals.count,
                smartYards: smart,
                averageYards: avg,
                minYards: vals.first ?? avg,
                maxYards: vals.last ?? avg
            )
        }
    }

    static func recommendClub(forEffectiveYards yards: Double, stats: [ClubDistanceStats]) -> ClubDistanceStats? {
        guard yards > 0 else { return nil }
        return stats
            .filter { $0.smartYards > 0 }
            .min { abs($0.smartYards - yards) < abs($1.smartYards - yards) }
    }

    private static func interpolate(_ table: [(Double, Double)], x: Double) -> Double {
        guard let first = table.first, let last = table.last else { return 0 }
        if x <= first.0 { return first.1 }
        if x >= last.0 { return last.1 }
        for i in 1..<table.count {
            let p0 = table[i - 1]
            let p1 = table[i]
            if x <= p1.0 {
                let t = (x - p0.0) / (p1.0 - p0.0)
                return p0.1 + t * (p1.1 - p0.1)
            }
        }
        return last.1
    }
}
