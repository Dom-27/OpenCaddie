import Foundation
import AVFoundation
import CoreLocation
import Combine

/// Captures mono 48 kHz audio without voice processing and decodes live 17-20 kHz
/// Arccos Smart Sensor FSK chirps in the background.
final class AudioShotProvider: ObservableObject, ShotEventProvider {
    let source: ShotSource = .phoneMic

    @Published private(set) var isActive: Bool = false
    @Published private(set) var statusMessage: String = "Mic stopped"
    @Published private(set) var activeSampleRate: Double = 48_000
    @Published private(set) var dominantFrequencyHz: Double = .nan
    @Published private(set) var impactLevelDb: Double = -200
    @Published private(set) var currentReading: TagReading = .empty
    @Published private(set) var activeClubId: String?
    @Published private(set) var activeClubName: String?
    @Published private(set) var recentEvents: [String] = []
    @Published private(set) var frequencyHistory: [Double] = []
    @Published var cooldownSeconds: TimeInterval = 6.0

    var onShotEvent: ((ShotEvent) -> Void)?
    var onReadingUpdated: ((TagReading) -> Void)?
    var clubLookup: (([Int], Double) -> (id: String, name: String)?)?
    var locationProvider: (() -> CLLocation?)?

    private let engine = AVAudioEngine()
    private let dspQueue = DispatchQueue(label: "com.opencaddie.audio.dsp", qos: .userInitiated)
    private var tracker: ToneTracker?
    private var heldReading: TagReading = .empty
    private var lastShotEmitDate: Date = .distantPast
    private var lastEmittedHitMs: Double = -.infinity
    private var lastClassifyTime: TimeInterval = 0
    private var notificationObservers: [NSObjectProtocol] = []
    private var shouldResumeAfterInterruption = false

    private let retentionSeconds: Double = 10.0
    private let classifyIntervalSeconds: TimeInterval = 0.25
    private let historyCapacity: Int = 120

    init() {
        registerNotifications()
    }

    deinit {
        stop()
        for obs in notificationObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func start() {
        guard !isActive else { return }

        AVAudioApplication.requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                if granted {
                    self.configureAndStartEngine()
                } else {
                    self.statusMessage = "Microphone permission denied"
                }
            }
        }
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning {
            engine.stop()
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        isActive = false
        statusMessage = "Mic stopped"
    }

    func resetReading() {
        dspQueue.async { [weak self] in
            self?.heldReading = .empty
            self?.lastEmittedHitMs = -.infinity
            DispatchQueue.main.async {
                self?.currentReading = .empty
                self?.activeClubId = nil
                self?.activeClubName = nil
            }
        }
    }

    /// Runs an offline diagnostic buffer through the exact live decoder pipeline.
    func injectDiagnosticSamples(_ samples: [Float], sampleRate: Double) {
        dspQueue.async { [weak self] in
            guard let self else { return }
            do {
                let localTracker = try ToneTracker(sampleRate: sampleRate)
                localTracker.push(samples)
                let events = UltrasonicDecoder.classify(localTracker.track())
                let reading = ReadingTracker.merge(prev: .empty, events: events)
                self.processReading(reading, events: events)
            } catch {
                DispatchQueue.main.async {
                    self.statusMessage = "Diagnostic error: \(error.localizedDescription)"
                }
            }
        }
    }

    private func configureAndStartEngine() {
        do {
            let session = AVAudioSession.sharedInstance()
            // Strictly .measurement + [.mixWithOthers, .allowBluetoothA2DP]:
            // disables voice processing (which kills >8-10 kHz) and avoids HFP 16 kHz downsampling.
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.mixWithOthers, .allowBluetoothA2DP]
            )
            try session.setPreferredSampleRate(48_000)
            try session.setPreferredIOBufferDuration(0.01)
            try session.setActive(true)

            let inputNode = engine.inputNode
            let hwFormat = inputNode.outputFormat(forBus: 0)
            let sampleRate = hwFormat.sampleRate > 0 ? hwFormat.sampleRate : 48_000

            guard sampleRate / 2.0 > 21_000 else {
                statusMessage = "Mic sample rate too low (\(Int(sampleRate)) Hz); need 48 kHz mono"
                return
            }

            let newTracker = try ToneTracker(sampleRate: sampleRate)
            dspQueue.sync {
                self.tracker = newTracker
                self.heldReading = .empty
                self.lastClassifyTime = 0
            }

            // Use hardware native channel layout and extract channel 0 manually to enforce mono processing
            // without asking AVAudioEngine for a mismatched stereo format.
            inputNode.removeTap(onBus: 0)
            let bufferSize: AVAudioFrameCount = 2048
            inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: hwFormat) { [weak self] buffer, _ in
                guard let self, let channelData = buffer.floatChannelData else { return }
                let frameLength = Int(buffer.frameLength)
                guard frameLength > 0 else { return }
                // Copy channel 0 only (mono 48 kHz) before crossing threads.
                let mono = Array(UnsafeBufferPointer(start: channelData[0], count: frameLength))
                self.dspQueue.async {
                    self.ingestSamples(mono)
                }
            }

            engine.prepare()
            try engine.start()

            activeSampleRate = sampleRate
            isActive = true
            statusMessage = String(format: "Listening %.1f kHz mono (17–20 kHz)", sampleRate / 1000.0)
        } catch {
            statusMessage = "Audio start failed: \(error.localizedDescription)"
            isActive = false
        }
    }

    private func ingestSamples(_ samples: [Float]) {
        guard let tracker else { return }
        tracker.push(samples)
        tracker.trim(seconds: retentionSeconds)

        let domHz = tracker.latestDominantHz
        let impDb = tracker.latestImpactDb

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastClassifyTime >= classifyIntervalSeconds {
            lastClassifyTime = now
            let events = UltrasonicDecoder.classify(tracker.track())
            heldReading = ReadingTracker.merge(prev: heldReading, events: events)
            processReading(heldReading, events: events)

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.dominantFrequencyHz = domHz
                self.impactLevelDb = impDb
                self.frequencyHistory.append(domHz.isNaN ? 0 : domHz)
                if self.frequencyHistory.count > self.historyCapacity {
                    self.frequencyHistory.removeFirst(self.frequencyHistory.count - self.historyCapacity)
                }
            }
        }
    }

    private func processReading(_ reading: TagReading, events: [TagEvent]) {
        var resolvedClub: (id: String, name: String)?
        if let frames = reading.frames, frames.isSolid {
            resolvedClub = clubLookup?(frames.symbols, frames.restHz)
        }

        let summaryLines = events.suffix(6).reversed().map { $0.descriptionText }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.currentReading = reading
            self.activeClubId = resolvedClub?.id
            self.activeClubName = resolvedClub?.name
            self.recentEvents = Array(summaryLines)
            self.onReadingUpdated?(reading)
        }

        // Emit a ShotEvent once per hit signal, respecting the configurable debounce cooldown.
        guard let frames = reading.frames, frames.isSolid,
              reading.hasHitSignal,
              let hitMs = reading.hitTimestampMs else {
            return
        }

        // Prevent re-emitting the same hit signal across sliding-window updates.
        guard hitMs > lastEmittedHitMs + 500 else { return }

        let now = Date()
        guard now.timeIntervalSince(lastShotEmitDate) >= cooldownSeconds else { return }

        lastEmittedHitMs = hitMs
        lastShotEmitDate = now

        let loc = locationProvider?()
        let event = ShotEvent(
            source: .phoneMic,
            clubId: resolvedClub?.id,
            rawSensorFrame: UltrasonicDecoder.formatSymbolsASCII(frames.symbols),
            timestamp: now,
            latitude: loc?.coordinate.latitude ?? 0,
            longitude: loc?.coordinate.longitude ?? 0,
            horizontalAccuracyMeters: loc?.horizontalAccuracy ?? -1,
            eventType: .shot
        )

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let clubLabel = resolvedClub?.name ?? "Unmapped Club"
            self.statusMessage = "Shot detected: \(clubLabel)"
            self.onShotEvent?(event)
        }
    }

    private func registerNotifications() {
        let nc = NotificationCenter.default
        let interruption = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let info = notification.userInfo,
                  let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

            switch type {
            case .began:
                self.shouldResumeAfterInterruption = self.isActive
                if self.engine.isRunning { self.engine.pause() }
                self.statusMessage = "Audio interrupted"
            case .ended:
                let optionsValue = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                if self.shouldResumeAfterInterruption && options.contains(.shouldResume) {
                    self.shouldResumeAfterInterruption = false
                    self.configureAndStartEngine()
                }
            @unknown default:
                break
            }
        }

        let routeChange = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self, self.isActive,
                  let info = notification.userInfo,
                  let reasonValue = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }
            if reason == .newDeviceAvailable || reason == .oldDeviceUnavailable {
                self.engine.inputNode.removeTap(onBus: 0)
                self.engine.stop()
                self.isActive = false
                self.configureAndStartEngine()
            }
        }

        notificationObservers = [interruption, routeChange]
    }
}
