import Foundation

/// Fetches free golf course geometry from OpenStreetMap via the Overpass API
/// and caches it locally as GeoJSON + structured JSON for full offline play.
final class OverpassCourseService {
    static let shared = OverpassCourseService()

    private let endpoint = URL(string: "https://overpass-api.de/api/interpreter")!
    private let cacheDirectory: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        cacheDirectory = docs.appendingPathComponent("Courses", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    struct CourseSearchResult: Identifiable, Hashable {
        let id: String
        let name: String
        let center: GeoCoordinate
        let distanceMeters: Double
    }

    func searchNearbyCourses(center: GeoCoordinate, radiusMeters: Int = 20_000) async throws -> [CourseSearchResult] {
        let query = """
        [out:json][timeout:25];
        (
          way["leisure"="golf_course"](around:\(radiusMeters),\(center.latitude),\(center.longitude));
          relation["leisure"="golf_course"](around:\(radiusMeters),\(center.latitude),\(center.longitude));
          way["golf"="course"](around:\(radiusMeters),\(center.latitude),\(center.longitude));
        );
        out center tags;
        """
        let json = try await executeOverpass(query: query)
        guard let elements = json["elements"] as? [[String: Any]] else { return [] }

        var results: [CourseSearchResult] = []
        var seen = Set<String>()
        for el in elements {
            let type = el["type"] as? String ?? "way"
            guard let osmId = el["id"] as? Int else { continue }
            let id = "\(type)-\(osmId)"
            guard seen.insert(id).inserted else { continue }
            let tags = el["tags"] as? [String: Any] ?? [:]
            guard let name = tags["name"] as? String, !name.isEmpty else { continue }
            guard let c = el["center"] as? [String: Any],
                  let lat = c["lat"] as? Double,
                  let lon = c["lon"] as? Double else { continue }
            let coord = GeoCoordinate(latitude: lat, longitude: lon)
            results.append(CourseSearchResult(
                id: id,
                name: name,
                center: coord,
                distanceMeters: center.distanceMeters(to: coord)
            ))
        }
        return results.sorted { $0.distanceMeters < $1.distanceMeters }
    }

    func fetchAndCacheCourse(id: String, name: String, center: GeoCoordinate, radiusMeters: Int = 2_000) async throws -> GolfCourseData {
        let query = """
        [out:json][timeout:30];
        (
          way["golf"~"^(hole|tee|fairway|green|bunker|water_hazard)$"](around:\(radiusMeters),\(center.latitude),\(center.longitude));
          node["golf"="tee"](around:\(radiusMeters),\(center.latitude),\(center.longitude));
          node["golf"="green"](around:\(radiusMeters),\(center.latitude),\(center.longitude));
        );
        out geom tags;
        """
        let json = try await executeOverpass(query: query)
        let course = Self.parseOverpassResponse(json: json, id: id, name: name, center: center)
        try saveToCache(course)
        return course
    }

    static func parseOverpassResponse(json: [String: Any], id: String, name: String, center: GeoCoordinate) -> GolfCourseData {
        let elements = json["elements"] as? [[String: Any]] ?? []
        var features: [GolfFeatureData] = []
        var holeLines: [Int: (par: Int, coords: [GeoCoordinate])] = [:]
        var greensByHole: [Int: GeoCoordinate] = [:]
        var teesByHole: [Int: GeoCoordinate] = [:]

        for el in elements {
            guard let tags = el["tags"] as? [String: Any],
                  let golfTag = tags["golf"] as? String,
                  let kind = GolfFeatureKind(rawValue: golfTag) else { continue }
            let osmId = el["id"] as? Int ?? Int.random(in: 1...999_999)
            let featId = "\(kind.rawValue)-\(osmId)"
            let refStr = tags["ref"] as? String
            let holeNum = refStr.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            let par = (tags["par"] as? String).flatMap(Int.init)

            var coords: [GeoCoordinate] = []
            if let geom = el["geometry"] as? [[String: Any]] {
                coords = geom.compactMap { pt in
                    guard let lat = pt["lat"] as? Double, let lon = pt["lon"] as? Double else { return nil }
                    return GeoCoordinate(latitude: lat, longitude: lon)
                }
            } else if let lat = el["lat"] as? Double, let lon = el["lon"] as? Double {
                coords = [GeoCoordinate(latitude: lat, longitude: lon)]
            }
            guard !coords.isEmpty else { continue }

            let isPolygon = (kind == .fairway || kind == .green || kind == .bunker || kind == .waterHazard || kind == .tee) && coords.count >= 3
            let feature = GolfFeatureData(
                id: featId,
                kind: kind,
                name: tags["name"] as? String,
                holeNumber: holeNum,
                par: par,
                isPolygon: isPolygon,
                coordinates: coords
            )
            features.append(feature)

            if kind == .hole, let h = holeNum {
                holeLines[h] = (par: par ?? 4, coords: coords)
            } else if kind == .green, let h = holeNum, let c = feature.centroid {
                greensByHole[h] = c
            } else if kind == .tee, let h = holeNum, let c = feature.centroid {
                teesByHole[h] = c
            }
        }

        // Assemble structured holes
        let allHoleNumbers = Set(holeLines.keys).union(greensByHole.keys).union(teesByHole.keys).sorted()
        var holes: [CourseHoleData] = []
        for h in allHoleNumbers {
            let line = holeLines[h]
            let tee = teesByHole[h] ?? line?.coords.first
            let green = greensByHole[h] ?? line?.coords.last
            holes.append(CourseHoleData(
                number: h,
                par: line?.par ?? 4,
                tee: tee,
                greenCenter: green,
                centerline: line?.coords ?? []
            ))
        }

        return GolfCourseData(
            id: id,
            name: name,
            center: center,
            holes: holes,
            features: features,
            fetchedAt: Date()
        )
    }

    func saveToCache(_ course: GolfCourseData) throws {
        let base = sanitizedFileName(course.id)
        let geoURL = cacheDirectory.appendingPathComponent("\(base).geojson")
        let dataURL = cacheDirectory.appendingPathComponent("\(base).json")
        try course.toGeoJSONData().write(to: geoURL, options: .atomic)
        let encoded = try JSONEncoder().encode(course)
        try encoded.write(to: dataURL, options: .atomic)
    }

    func loadFromCache(courseId: String) -> GolfCourseData? {
        let base = sanitizedFileName(courseId)
        let dataURL = cacheDirectory.appendingPathComponent("\(base).json")
        guard let data = try? Data(contentsOf: dataURL) else { return nil }
        return try? JSONDecoder().decode(GolfCourseData.self, from: data)
    }

    func geoJSONFileName(for courseId: String) -> String {
        "\(sanitizedFileName(courseId)).geojson"
    }

    func deleteCachedCourse(courseId: String) {
        let base = sanitizedFileName(courseId)
        try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent("\(base).geojson"))
        try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent("\(base).json"))
    }

    private func sanitizedFileName(_ raw: String) -> String {
        raw.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression)
    }

    private func executeOverpass(query: String) async throws -> [String: Any] {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        let body = "data=" + (query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query)
        req.httpBody = body.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        return obj
    }
}
