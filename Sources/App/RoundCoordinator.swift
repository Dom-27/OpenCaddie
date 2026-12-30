import Foundation
import SwiftData
import CoreLocation
import Combine

/// Coordinates active round state, hardware mode switching, GPS/weather/elevation,
/// and unified ShotEvent persistence into SwiftData.
@MainActor
final class RoundCoordinator: ObservableObject {
    @Published var hardwareMode: HardwareMode = .phoneMic
    @Published var activeRound: RoundRecord?
    @Published var activeCourseData: GolfCourseData?
    @Published var currentHole: Int = 1
    @Published var weather: WeatherSnapshot?
    @Published var currentPlaysLike: PlaysLikeResult?
    @Published var targetCoordinate: GeoCoordinate?
    @Published var lastError: String?
    @Published var lastShotBanner: String?

    let audioProvider = AudioShotProvider()
    let bleProvider = BleLinkProvider()
    let bleInspector = BleGattInspector()
    let locationService = LocationService()

    private var modelContext: ModelContext?
    private var cachedClubs: [ClubRecord] = []
    private var cancellables = Set<AnyCancellable>()
    private var playerElevationMeters: Double?
    private var targetElevationMeters: Double?

    init() {
        audioProvider.locationProvider = { [weak self] in
            self?.locationService.currentLocation
        }
        audioProvider.clubLookup = { [weak self] symbols, restHz in
            self?.matchClub(symbols: symbols, restHz: restHz)
        }
        audioProvider.onShotEvent = { [weak self] event in
            Task { @MainActor in
                self?.handleIncomingEvent(event)
            }
        }

        bleProvider.locationProvider = { [weak self] in
            self?.locationService.currentLocation
        }
        bleProvider.onShotEvent = { [weak self] event in
            Task { @MainActor in
                self?.handleIncomingEvent(event)
            }
        }

        // Refresh Plays Like when GPS location updates.
        locationService.$currentLocation
            .compactMap { $0 }
            .throttle(for: .seconds(3), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                self?.recalculatePlaysLike()
            }
            .store(in: &cancellables)
    }

    func attach(modelContext: ModelContext) {
        self.modelContext = modelContext
        seedBagIfNeeded()
        reloadClubs()
    }

    func reloadClubs() {
        guard let modelContext else { return }
        let descriptor = FetchDescriptor<ClubRecord>(sortBy: [SortDescriptor(\.bagOrder)])
        cachedClubs = (try? modelContext.fetch(descriptor)) ?? []
    }

    private func seedBagIfNeeded() {
        guard let modelContext else { return }
        let count = (try? modelContext.fetchCount(FetchDescriptor<ClubRecord>())) ?? 0
        if count == 0 {
            for club in ClubRecord.defaultBag() {
                modelContext.insert(club)
            }
            try? modelContext.save()
        }
    }

    func startRound(courseName: String, courseData: GolfCourseData? = nil, mode: HardwareMode? = nil) {
        guard let modelContext else { return }
        let chosenMode = mode ?? hardwareMode
        hardwareMode = chosenMode

        let pars = courseData?.holePars ?? Array(repeating: 4, count: 18)
        let round = RoundRecord(
            courseId: courseData?.id,
            courseName: courseName,
            startedAt: Date(),
            hardwareMode: chosenMode,
            holePars: pars
        )
        modelContext.insert(round)
        try? modelContext.save()

        activeRound = round
        activeCourseData = courseData
        currentHole = 1
        targetCoordinate = courseData?.hole(1)?.greenCenter
        locationService.startTracking()
        activateHardwareMode(chosenMode)
        Task { await refreshEnvironment(force: true) }
    }

    func finishRound() {
        guard let round = activeRound, let modelContext else { return }
        round.endedAt = Date()
        round.isCompleted = true
        AnalyticsEngine.recomputeMetrics(for: round)
        try? modelContext.save()
        stopAllHardware()
        locationService.stopTracking()
        activeRound = nil
    }

    func switchHardwareMode(_ mode: HardwareMode) {
        hardwareMode = mode
        activeRound?.hardwareModeRaw = mode.rawValue
        try? modelContext?.save()
        if activeRound != nil {
            activateHardwareMode(mode)
        }
    }

    func activateHardwareMode(_ mode: HardwareMode) {
        stopAllHardware()
        switch mode {
        case .phoneMic:
            audioProvider.start()
        case .linkGen2:
            bleProvider.start()
        case .manual:
            break
        }
    }

    func stopAllHardware() {
        audioProvider.stop()
        bleProvider.stop()
    }

    func selectHole(_ hole: Int) {
        currentHole = max(1, min(18, hole))
        targetCoordinate = activeCourseData?.hole(currentHole)?.greenCenter
        targetElevationMeters = nil
        recalculatePlaysLike()
        Task { await refreshElevation() }
    }

    func setTarget(_ coordinate: GeoCoordinate) {
        targetCoordinate = coordinate
        recalculatePlaysLike()
        Task { await refreshElevation() }
    }

    func addManualShot(clubId: String?, lie: LieType, eventType: ShotEventType = .shot) {
        let loc = locationService.currentLocation
        let fallbackCoord = activeCourseData?.hole(currentHole)?.tee
        let lat = loc?.coordinate.latitude ?? fallbackCoord?.latitude ?? 0
        let lon = loc?.coordinate.longitude ?? fallbackCoord?.longitude ?? 0
        let acc = loc?.horizontalAccuracy ?? -1

        let event = ShotEvent(
            source: .manual,
            clubId: clubId,
            rawSensorFrame: nil,
            timestamp: Date(),
            latitude: lat,
            longitude: lon,
            horizontalAccuracyMeters: acc,
            eventType: eventType
        )
        handleIncomingEvent(event, overrideLie: lie)
    }

    func addPinMarkHere() {
        guard let round = activeRound, let modelContext else { return }
        let loc = locationService.currentLocation
        let coord = targetCoordinate ?? activeCourseData?.hole(currentHole)?.greenCenter
        let lat = loc?.coordinate.latitude ?? coord?.latitude ?? 0
        let lon = loc?.coordinate.longitude ?? coord?.longitude ?? 0
        let pin = PinMarkRecord(holeNumber: currentHole, latitude: lat, longitude: lon, source: .manual)
        pin.round = round
        modelContext.insert(pin)
        AnalyticsEngine.recomputeMetrics(for: round)
        try? modelContext.save()
        lastShotBanner = "Pin marked on Hole \(currentHole)"
    }

    func deleteShot(_ shot: RecordedShotRecord) {
        guard let modelContext, let round = activeRound else { return }
        modelContext.delete(shot)
        AnalyticsEngine.recomputeMetrics(for: round)
        try? modelContext.save()
    }

    func refreshEnvironment(force: Bool = false) async {
        guard let coord = locationService.currentCoordinate ?? activeCourseData?.center else { return }
        if let snap = await WeatherService.shared.fetchWeather(at: coord, force: force) {
            weather = snap
            activeRound?.weatherSummary = snap.summary
            try? modelContext?.save()
        }
        await refreshElevation()
        recalculatePlaysLike()
    }

    private func refreshElevation() async {
        if let p = locationService.currentCoordinate {
            playerElevationMeters = await ElevationService.shared.elevationMeters(at: p)
        }
        if let t = targetCoordinate {
            targetElevationMeters = await ElevationService.shared.elevationMeters(at: t)
        }
        recalculatePlaysLike()
    }

    func recalculatePlaysLike() {
        guard let from = locationService.currentCoordinate ?? activeCourseData?.hole(currentHole)?.tee,
              let to = targetCoordinate ?? activeCourseData?.hole(currentHole)?.greenCenter else {
            currentPlaysLike = nil
            return
        }
        let rawYards = from.distanceYards(to: to)
        let bearing = from.bearingDegrees(to: to)
        let elevDelta = (targetElevationMeters ?? 0) - (playerElevationMeters ?? 0)
        currentPlaysLike = PlaysLikeCalculator.calculate(
            rawYards: rawYards,
            shotBearingDegrees: bearing,
            elevationDeltaMeters: elevDelta,
            weather: weather
        )
    }

    private func handleIncomingEvent(_ event: ShotEvent, overrideLie: LieType? = nil) {
        guard let round = activeRound, let modelContext else { return }
        if event.eventType == .pinMark {
            let pin = PinMarkRecord(
                id: event.id,
                holeNumber: currentHole,
                latitude: event.latitude,
                longitude: event.longitude,
                timestamp: event.timestamp,
                source: event.source
            )
            pin.round = round
            modelContext.insert(pin)
            AnalyticsEngine.recomputeMetrics(for: round)
            try? modelContext.save()
            lastShotBanner = "Pin marked (\(event.source.displayName))"
            return
        }

        let defaultLie: LieType
        if let overrideLie {
            defaultLie = overrideLie
        } else if event.clubId == "putter" {
            defaultLie = .green
        } else if round.shots.filter({ $0.holeNumber == currentHole }).isEmpty {
            defaultLie = .tee
        } else {
            defaultLie = .fairway
        }

        let record = RecordedShotRecord(from: event, holeNumber: currentHole, lie: defaultLie)
        record.round = round
        modelContext.insert(record)
        AnalyticsEngine.recomputeMetrics(for: round)
        try? modelContext.save()

        let clubLabel = cachedClubs.first(where: { $0.id == event.clubId })?.shortCode ?? event.clubId ?? event.eventType.displayName
        lastShotBanner = "\(event.source.displayName): \(clubLabel) logged (Hole \(currentHole))"
    }

    private func matchClub(symbols: [Int], restHz: Double) -> (id: String, name: String)? {
        // Exact resting frame match first (also allow putter hit frame).
        for club in cachedClubs {
            if let mapped = club.restingSymbols, mapped == symbols {
                if let r = club.restHz, abs(r - restHz) <= 60 {
                    return (club.id, club.name)
                }
                return (club.id, club.name)
            }
            if let hit = club.hitSymbols, hit == symbols {
                return (club.id, club.name)
            }
        }
        return nil
    }
}
