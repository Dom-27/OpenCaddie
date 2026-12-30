import XCTest
@testable import OpenCaddie

final class CoreSystemsTests: XCTestCase {
    func testHexCodingRoundTrip() {
        let input = "01 A0 FF 10"
        guard let data = HexCoding.data(from: input) else {
            return XCTFail("Expected valid hex decode")
        }
        XCTAssertEqual(data, Data([0x01, 0xA0, 0xFF, 0x10]))
        XCTAssertEqual(HexCoding.hexString(from: data), "01 A0 FF 10")
        XCTAssertNil(HexCoding.data(from: "ZZ"))
        XCTAssertNil(HexCoding.data(from: "123"))
    }

    func testLinkPacketParserShotPayload() {
        var config = LinkProtocolConfig.fallback
        config = LinkProtocolConfig(
            schemaVersion: 1,
            deviceName: "Test",
            fccId: "2ACQZ-L1",
            status: "configured",
            notes: "",
            scanHints: config.scanHints,
            restoreIdentifier: config.restoreIdentifier,
            autoConnect: true,
            primaryServiceUUID: "1234",
            characteristics: config.characteristics,
            commands: config.commands,
            packetParsers: LinkProtocolConfig.PacketParsers(
                endianness: "little",
                shot: LinkProtocolConfig.PacketLayout(
                    enabled: true,
                    minLengthBytes: 17,
                    opcodeOffset: 0,
                    opcodeValueHex: "01",
                    timestampOffset: -1,
                    timestampFormat: "uint32_unix_s",
                    latitudeOffset: 1,
                    latitudeFormat: "int32_e7",
                    longitudeOffset: 5,
                    longitudeFormat: "int32_e7",
                    accuracyOffset: 9,
                    accuracyFormat: "uint16_dm",
                    sensorFrameOffset: 11,
                    sensorFrameLength: 6,
                    sensorFrameFormat: "int8_symbols"
                ),
                pinMark: config.packetParsers.pinMark,
                gpsFix: config.packetParsers.gpsFix
            )
        )

        var bytes: [UInt8] = [0x01]
        let latE7 = Int32(36_568_2000).littleEndian
        let lonE7 = Int32(-121_950_5000).littleEndian
        let accDm = UInt16(35).littleEndian
        withUnsafeBytes(of: latE7) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: lonE7) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: accDm) { bytes.append(contentsOf: $0) }
        let syms: [Int8] = [4, -1, -2, 1, -4, -3]
        bytes.append(contentsOf: syms.map { UInt8(bitPattern: $0) })

        let parser = LinkPacketParser(config: config)
        guard case .shot(let event)? = parser.parse(data: Data(bytes), fallbackLat: 0, fallbackLon: 0, fallbackAcc: 0) else {
            return XCTFail("Expected decoded Link shot event")
        }
        XCTAssertEqual(event.source, .linkGen2)
        XCTAssertEqual(event.latitude, 36.5682, accuracy: 1e-6)
        XCTAssertEqual(event.longitude, -121.9505, accuracy: 1e-6)
        XCTAssertEqual(event.horizontalAccuracyMeters, 3.5, accuracy: 0.01)
        XCTAssertEqual(event.rawSensorFrame, "+4 -1 -2 +1 -4 -3")
    }

    func testPlaysLikeCalculatorSlopeAndHeadwind() {
        let weather = WeatherSnapshot(
            windSpeedMph: 10,
            windDirectionDegrees: 0, // blowing from North
            temperatureF: 70,
            relativeHumidityPct: 50,
            surfacePressureHpa: 1013.25,
            fetchedAt: Date()
        )
        // Playing North (0°) into a 10 mph headwind, 3 m (9.84 ft) uphill.
        let result = PlaysLikeCalculator.calculate(
            rawYards: 150,
            shotBearingDegrees: 0,
            elevationDeltaMeters: 3.0,
            weather: weather
        )
        XCTAssertEqual(result.headwindMph, 10, accuracy: 0.1)
        XCTAssertEqual(result.slopeAdjustmentYards, 3.28, accuracy: 0.1)
        XCTAssertEqual(result.windAdjustmentYards, 15, accuracy: 0.1)
        XCTAssertGreaterThan(result.playsLikeYards, 165)
    }

    func testAnalyticsStrokesGainedAndClubRecommendation() {
        let sg = AnalyticsEngine.strokesGained(
            startLie: .fairway,
            startDistanceYards: 150,
            endLie: .green,
            endDistanceYards: 5 // 15 ft
        )
        // Expected fairway 150 (~2.98) - green 15ft (~1.78) - 1 = +0.20
        XCTAssertGreaterThan(sg, 0.1)
        XCTAssertLessThan(sg, 0.35)

        let stats = [
            ClubDistanceStats(clubId: "iron7", name: "7 Iron", shortCode: "7I", shotCount: 10, smartYards: 162, averageYards: 160, minYards: 150, maxYards: 170),
            ClubDistanceStats(clubId: "iron8", name: "8 Iron", shortCode: "8I", shotCount: 10, smartYards: 148, averageYards: 146, minYards: 138, maxYards: 156)
        ]
        XCTAssertEqual(AnalyticsEngine.recommendClub(forEffectiveYards: 159, stats: stats)?.clubId, "iron7")
        XCTAssertEqual(AnalyticsEngine.recommendClub(forEffectiveYards: 150, stats: stats)?.clubId, "iron8")
    }

    func testOverpassParsingAndGeoJSON() {
        let sample: [String: Any] = [
            "elements": [
                [
                    "type": "way",
                    "id": 1001,
                    "tags": ["golf": "hole", "ref": "1", "par": "4"],
                    "geometry": [
                        ["lat": 36.5680, "lon": -121.9500],
                        ["lat": 36.5710, "lon": -121.9500]
                    ]
                ],
                [
                    "type": "way",
                    "id": 1002,
                    "tags": ["golf": "green", "ref": "1"],
                    "geometry": [
                        ["lat": 36.5710, "lon": -121.9501],
                        ["lat": 36.5711, "lon": -121.9499],
                        ["lat": 36.5709, "lon": -121.9499]
                    ]
                ]
            ]
        ]
        let course = OverpassCourseService.parseOverpassResponse(
            json: sample,
            id: "way-1",
            name: "Test Links",
            center: GeoCoordinate(latitude: 36.569, longitude: -121.95)
        )
        XCTAssertEqual(course.holes.count, 1)
        XCTAssertEqual(course.holes[0].par, 4)
        XCTAssertEqual(course.features.count, 2)
        XCTAssertFalse(course.toGeoJSONData().isEmpty)
    }

    func testImportOSSTagLabExampleCodebook() throws {
        let bundle = Bundle(for: Self.self)
        guard let url = bundle.url(forResource: "codebook.example", withExtension: "json", subdirectory: "Fixtures/osstaglab") else {
            return XCTFail("Missing codebook.example.json fixture")
        }
        let data = try Data(contentsOf: url)
        let clubs = ClubRecord.defaultBag()
        let updated = try CodebookIO.importJSON(data, into: clubs)
        XCTAssertGreaterThan(updated, 0)
        XCTAssertTrue(clubs.first(where: { $0.id == "driver" })?.isMapped == true)
    }
}
