import Foundation

struct WeatherSnapshot: Codable, Equatable {
    let windSpeedMph: Double
    let windDirectionDegrees: Double // Meteorological: direction wind is blowing FROM
    let temperatureF: Double
    let relativeHumidityPct: Double
    let surfacePressureHpa: Double
    let fetchedAt: Date

    var summary: String {
        let dir = Self.compassDirection(windDirectionDegrees)
        return String(format: "%.0f°F · Wind %.0f mph %@ · %.0f%% RH", temperatureF, windSpeedMph, dir, relativeHumidityPct)
    }

    static func compassDirection(_ deg: Double) -> String {
        let dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let normalized = (deg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let idx = Int((normalized + 22.5) / 45.0) % 8
        return dirs[idx]
    }
}

/// Elevation lookup using free USGS 3DEP 1m LiDAR (US) with Open-Meteo Elevation fallback.
final class ElevationService {
    static let shared = ElevationService()

    func elevationMeters(at coord: GeoCoordinate) async -> Double? {
        if let usgs = await fetchUSGS3DEP(coord: coord) {
            return usgs
        }
        return await fetchOpenMeteo(coord: coord)
    }

    private func fetchUSGS3DEP(coord: GeoCoordinate) async -> Double? {
        var comps = URLComponents(string: "https://epqs.nationalmap.gov/v1/json")!
        comps.queryItems = [
            URLQueryItem(name: "x", value: String(format: "%.6f", coord.longitude)),
            URLQueryItem(name: "y", value: String(format: "%.6f", coord.latitude)),
            URLQueryItem(name: "units", value: "Meters"),
            URLQueryItem(name: "wkid", value: "4326"),
            URLQueryItem(name: "includeDate", value: "false")
        ]
        guard let url = comps.url else { return nil }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let value = json["value"] as? Double,
                  value > -500 && value < 9_000 else {
                return nil
            }
            return value
        } catch {
            return nil
        }
    }

    private func fetchOpenMeteo(coord: GeoCoordinate) async -> Double? {
        var comps = URLComponents(string: "https://api.open-meteo.com/v1/elevation")!
        comps.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.5f", coord.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.5f", coord.longitude))
        ]
        guard let url = comps.url else { return nil }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let elev = (json["elevation"] as? [Double])?.first else {
                return nil
            }
            return elev
        } catch {
            return nil
        }
    }
}

/// Live weather from Open-Meteo Forecast API (zero API key, free).
final class WeatherService {
    static let shared = WeatherService()

    private var cached: WeatherSnapshot?
    private var cachedCoord: GeoCoordinate?

    func fetchWeather(at coord: GeoCoordinate, force: Bool = false) async -> WeatherSnapshot? {
        if !force, let cached, let cachedCoord,
           Date().timeIntervalSince(cached.fetchedAt) < 1200,
           cachedCoord.distanceMeters(to: coord) < 5_000 {
            return cached
        }

        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        comps.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.5f", coord.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.5f", coord.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,relative_humidity_2m,surface_pressure,wind_speed_10m,wind_direction_10m"),
            URLQueryItem(name: "temperature_unit", value: "fahrenheit"),
            URLQueryItem(name: "wind_speed_unit", value: "mph")
        ]
        guard let url = comps.url else { return cached }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let current = json["current"] as? [String: Any] else {
                return cached
            }
            let snap = WeatherSnapshot(
                windSpeedMph: current["wind_speed_10m"] as? Double ?? 0,
                windDirectionDegrees: current["wind_direction_10m"] as? Double ?? 0,
                temperatureF: current["temperature_2m"] as? Double ?? 70,
                relativeHumidityPct: current["relative_humidity_2m"] as? Double ?? 50,
                surfacePressureHpa: current["surface_pressure"] as? Double ?? 1013.25,
                fetchedAt: Date()
            )
            cached = snap
            cachedCoord = coord
            return snap
        } catch {
            return cached
        }
    }
}

struct PlaysLikeResult: Equatable {
    let rawYards: Double
    let playsLikeYards: Double
    let slopeAdjustmentYards: Double
    let windAdjustmentYards: Double
    let airAdjustmentYards: Double
    let headwindMph: Double // positive = into wind, negative = helping tailwind
    let crosswindMph: Double // positive = blowing L->R relative to shot line
    let elevationDeltaFeet: Double
}

/// Physics-based Arccos-style "Plays Like" yardage calculator.
enum PlaysLikeCalculator {
    static func calculate(
        rawYards: Double,
        shotBearingDegrees: Double,
        elevationDeltaMeters: Double,
        weather: WeatherSnapshot?
    ) -> PlaysLikeResult {
        guard rawYards > 0 else {
            return PlaysLikeResult(
                rawYards: 0,
                playsLikeYards: 0,
                slopeAdjustmentYards: 0,
                windAdjustmentYards: 0,
                airAdjustmentYards: 0,
                headwindMph: 0,
                crosswindMph: 0,
                elevationDeltaFeet: 0
            )
        }

        // Slope rule: ~1 yard per 3 ft (0.914 m) of elevation change.
        let elevationDeltaFeet = elevationDeltaMeters * 3.28084
        let slopeAdj = elevationDeltaFeet / 3.0

        var windAdj = 0.0
        var airAdj = 0.0
        var headwind = 0.0
        var crosswind = 0.0

        if let w = weather {
            // Meteorological wind direction is FROM; angle relative to shot bearing.
            let relRad = (w.windDirectionDegrees - shotBearingDegrees) * .pi / 180.0
            headwind = w.windSpeedMph * cos(relRad)
            crosswind = -w.windSpeedMph * sin(relRad)

            // Standard aerodynamic golf approximation:
            // Headwind hurts ~1% per mph; tailwind helps ~0.55% per mph.
            let windPct = headwind >= 0 ? (headwind * 0.01) : (headwind * 0.0055)
            windAdj = rawYards * windPct

            // Air density adjustment from temperature (baseline 70°F), pressure (1013.25 hPa), humidity (50%).
            let tempFactor = (70.0 - w.temperatureF) * 0.0018
            let pressureFactor = ((w.surfacePressureHpa - 1013.25) / 1013.25) * 0.35
            let humidityFactor = (50.0 - w.relativeHumidityPct) * 0.00015
            airAdj = rawYards * (tempFactor + pressureFactor + humidityFactor)
        }

        let effective = max(1, rawYards + slopeAdj + windAdj + airAdj)
        return PlaysLikeResult(
            rawYards: rawYards,
            playsLikeYards: effective,
            slopeAdjustmentYards: slopeAdj,
            windAdjustmentYards: windAdj,
            airAdjustmentYards: airAdj,
            headwindMph: headwind,
            crosswindMph: crosswind,
            elevationDeltaFeet: elevationDeltaFeet
        )
    }
}
