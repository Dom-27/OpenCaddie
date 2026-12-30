import Foundation
import CoreLocation

struct GeoCoordinate: Codable, Equatable, Hashable {
    let latitude: Double
    let longitude: Double

    var clLocationCoordinate2D: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    func distanceMeters(to other: GeoCoordinate) -> Double {
        GeoMath.distanceMeters(from: self, to: other)
    }

    func distanceYards(to other: GeoCoordinate) -> Double {
        distanceMeters(to: other) * 1.0936133
    }

    func bearingDegrees(to other: GeoCoordinate) -> Double {
        GeoMath.bearingDegrees(from: self, to: other)
    }
}

enum GolfFeatureKind: String, Codable, CaseIterable {
    case course
    case hole
    case tee
    case fairway
    case green
    case bunker
    case waterHazard = "water_hazard"
}

struct GolfFeatureData: Codable, Identifiable, Equatable {
    let id: String
    let kind: GolfFeatureKind
    let name: String?
    let holeNumber: Int?
    let par: Int?
    let isPolygon: Bool
    let coordinates: [GeoCoordinate]

    var centroid: GeoCoordinate? {
        guard !coordinates.isEmpty else { return nil }
        let lat = coordinates.map(\.latitude).reduce(0, +) / Double(coordinates.count)
        let lon = coordinates.map(\.longitude).reduce(0, +) / Double(coordinates.count)
        return GeoCoordinate(latitude: lat, longitude: lon)
    }
}

struct CourseHoleData: Codable, Identifiable, Equatable {
    var id: Int { number }
    let number: Int
    let par: Int
    let tee: GeoCoordinate?
    let greenCenter: GeoCoordinate?
    let centerline: [GeoCoordinate]

    var yardage: Double? {
        if let tee, let greenCenter {
            return tee.distanceYards(to: greenCenter)
        }
        guard centerline.count >= 2 else { return nil }
        var total = 0.0
        for i in 1..<centerline.count {
            total += centerline[i - 1].distanceYards(to: centerline[i])
        }
        return total
    }
}

struct GolfCourseData: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let center: GeoCoordinate
    let holes: [CourseHoleData]
    let features: [GolfFeatureData]
    let fetchedAt: Date

    var holePars: [Int] {
        if holes.isEmpty {
            return Array(repeating: 4, count: 18)
        }
        let maxHole = max(18, holes.map(\.number).max() ?? 18)
        var pars = Array(repeating: 4, count: maxHole)
        for hole in holes where hole.number >= 1 && hole.number <= maxHole {
            pars[hole.number - 1] = hole.par
        }
        return pars
    }

    func hole(_ number: Int) -> CourseHoleData? {
        holes.first(where: { $0.number == number })
    }

    func toGeoJSONData() -> Data {
        let fc: [String: Any] = [
            "type": "FeatureCollection",
            "properties": [
                "id": id,
                "name": name,
                "centerLat": center.latitude,
                "centerLon": center.longitude
            ],
            "features": features.map { feat -> [String: Any] in
                let coords = feat.coordinates.map { [$0.longitude, $0.latitude] }
                let geometry: [String: Any]
                if feat.isPolygon && coords.count >= 3 {
                    var ring = coords
                    if ring.first != ring.last, let first = ring.first {
                        ring.append(first)
                    }
                    geometry = ["type": "Polygon", "coordinates": [ring]]
                } else if coords.count >= 2 {
                    geometry = ["type": "LineString", "coordinates": coords]
                } else if let first = coords.first {
                    geometry = ["type": "Point", "coordinates": first]
                } else {
                    geometry = ["type": "Point", "coordinates": [0.0, 0.0]]
                }
                var props: [String: Any] = ["golf": feat.kind.rawValue, "id": feat.id]
                if let name = feat.name { props["name"] = name }
                if let hole = feat.holeNumber { props["ref"] = String(hole) }
                if let par = feat.par { props["par"] = par }
                return [
                    "type": "Feature",
                    "properties": props,
                    "geometry": geometry
                ]
            }
        ]
        return (try? JSONSerialization.data(withJSONObject: fc, options: [.prettyPrinted])) ?? Data()
    }
}

enum GeoMath {
    private static let earthRadiusMeters = 6_371_000.0

    static func distanceMeters(from a: GeoCoordinate, to b: GeoCoordinate) -> Double {
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let dLat = (b.latitude - a.latitude) * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180

        let h = sin(dLat / 2) * sin(dLat / 2) +
            cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadiusMeters * atan2(sqrt(h), sqrt(1 - h))
    }

    static func distanceYards(fromLat lat1: Double, lon1: Double, toLat lat2: Double, lon2: Double) -> Double {
        distanceMeters(
            from: GeoCoordinate(latitude: lat1, longitude: lon1),
            to: GeoCoordinate(latitude: lat2, longitude: lon2)
        ) * 1.0936133
    }

    static func bearingDegrees(from a: GeoCoordinate, to b: GeoCoordinate) -> Double {
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180 / .pi
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }
}
