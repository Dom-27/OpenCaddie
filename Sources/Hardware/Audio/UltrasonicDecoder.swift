import Foundation
import Accelerate

// Direct Swift/Accelerate port of OSSGolf OSSTagLab web/tag-decoder.js (MIT License).
// Copyright (c) 2026 OSSGolf and contributors.

enum TagProtocol {
    static let gridHz: Double = 100
    static let symbolsPerFrame: Int = 6
    static let symbolMs: Double = 10
    static let slotMs: Double = 20.6
    static let framePeriodMs: Double = 172.7
    static let hopMs: Double = 18
    static let restMatchHz: Double = 50
    static let frameChangeSymbols: Int = 4
    static let solidMinRepeats: Int = 3
    static let solidMinShare: Double = 0.5
}

private enum TrackConfig {
    static let windowMs: Double = 10
    static let hopMs: Double = 1
    static let padFactor: Int = 4
    static let bandLoHz: Double = 16500
    static let bandHiHz: Double = 21000
    static let noiseLoHz: Double = 15000
    static let noiseHiHz: Double = 22000
    static let minSnrDb: Double = 15
}

private enum ImpactConfig {
    static let bandLoHz: Double = 2000
    static let bandHiHz: Double = 8000
    static let riseDb: Double = 15
    static let mergeMs: Double = 60
    static let maxMs: Double = 300
    static let floorDb: Double = -200
    static let minAudibleShare: Double = 0.2
}

private enum ClassifyConfig {
    static let bridgeGapMs: Double = 30
    static let minBurstMs: Double = 40
    static let steadyToleranceHz: Double = 40
    static let minRestRunMs: Double = 25
    static let restChangeHz: Double = TagProtocol.restMatchHz
    static let departureHz: Double = 50
    static let frameMinMs: Double = 95
    static let frameMaxMs: Double = 130
    static let slotReadFromMs: Double = 3.5
    static let slotReadToMs: Double = 7
    static let maxGridErrorHz: Double = 35
    static let minSlotFill: Double = 0.5
    static let startSearchEarlyMs: Double = 10
    static let startSearchLateMs: Double = 6
    static let symbolCoreFromMs: Double = 1.5
    static let symbolCoreToMs: Double = 9
    static let fillPeriodMs: Double = 172.2
    static let periodToleranceMs: Double = 2
    static let minPeriodsMeasured: Int = 3
    static let minSymbolsHeard: Int = 3
    static let maxMissedSymbols: Int = 1
    static let blipMinMs: Double = 6
    static let blipMaxMs: Double = 32
    static let minHopBlips: Int = 3
    static let realHopMinMs: Double = 12
    static let realHopMinHz: Double = 150
    static let hopRegularity: Double = 0.6
    static let hopIntervalTolerance: Double = 0.15
    static let minToneMs: Double = 120
    static let minToneSteadiness: Double = 0.75
}

func computeMedian(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return .nan }
    let sorted = values.sorted()
    let mid = sorted.count >> 1
    return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
}

func computeMedian(_ values: ArraySlice<Double>) -> Double {
    guard !values.isEmpty else { return .nan }
    let sorted = values.sorted()
    let mid = sorted.count >> 1
    return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
}

private func nextPow2(_ n: Int) -> Int {
    var p = 1
    while p < n { p <<= 1 }
    return p
}

struct ToneTrack {
    let hz: [Double]
    let impactDb: [Double]
    let hopMs: Double
    let startMs: Double
}

struct FramesEvent: Equatable, Codable {
    var startMs: Double
    var endMs: Double
    var restHz: Double
    var symbols: [Int]
    var repeats: Int
    var frames: Int
    var periodMs: Double?

    var isSolid: Bool {
        repeats >= TagProtocol.solidMinRepeats &&
            frames > 0 &&
            Double(repeats) / Double(frames) >= TagProtocol.solidMinShare
    }
}

struct HopEvent: Equatable, Codable {
    var startMs: Double
    var endMs: Double
    var restHz: Double
    var offsetHz: Double
    var periodMs: Double
    var hops: Int
}

struct ToneEvent: Equatable, Codable {
    var startMs: Double
    var endMs: Double
    var hz: Double
}

struct ImpactEvent: Equatable, Codable {
    var startMs: Double
    var endMs: Double
    var riseDb: Double
}

enum TagEvent: Equatable {
    case frames(FramesEvent)
    case hop(HopEvent)
    case tone(ToneEvent)
    case impact(ImpactEvent)

    var startMs: Double {
        switch self {
        case .frames(let e): return e.startMs
        case .hop(let e): return e.startMs
        case .tone(let e): return e.startMs
        case .impact(let e): return e.startMs
        }
    }

    var endMs: Double {
        switch self {
        case .frames(let e): return e.endMs
        case .hop(let e): return e.endMs
        case .tone(let e): return e.endMs
        case .impact(let e): return e.endMs
        }
    }

    var kindName: String {
        switch self {
        case .frames: return "frames"
        case .hop: return "hop"
        case .tone: return "tone"
        case .impact: return "impact"
        }
    }

    var descriptionText: String {
        switch self {
        case .frames(let e):
            return "Data frames \(UltrasonicDecoder.formatSymbols(e.symbols)), rest \(UltrasonicDecoder.formatKHz(e.restHz)), \(e.repeats) of \(e.frames) frames agree"
        case .hop(let e):
            let sign = e.offsetHz >= 0 ? "+" : "−"
            return String(format: "Hop pattern, rest %@, jumps %@%.0f Hz every %.1f ms, %d jumps",
                          UltrasonicDecoder.formatKHz(e.restHz), sign, abs(e.offsetHz), e.periodMs, e.hops)
        case .impact(let e):
            return String(format: "Tap or strike, %.0f dB above the room", e.riseDb)
        case .tone(let e):
            return String(format: "Single tone %@ for %.0f ms", UltrasonicDecoder.formatKHz(e.hz), e.endMs - e.startMs)
        }
    }
}

enum ToneTrackerError: Error, LocalizedError {
    case sampleRateTooLow(Double)

    var errorDescription: String? {
        switch self {
        case .sampleRateTooLow(let sr):
            return "Sample rate \(Int(sr)) Hz cannot represent the \(Int(TrackConfig.bandHiHz)) Hz tag band (need > \(Int(TrackConfig.bandHiHz * 2)) Hz)."
        }
    }
}

/// Streaming dominant-tone tracker backed by Apple's Accelerate (vDSP) double-precision radix-2 FFT.
final class ToneTracker {
    let sampleRate: Double
    let hopMs: Double

    private let windowLength: Int
    private let hopSamples: Int
    private let fftSize: Int
    private let log2n: vDSP_Length
    private let fftSetup: FFTSetupD

    private let taper: [Double]
    private var re: [Double]
    private var im: [Double]
    private var power: [Double]
    private var noiseScratch: [Double]

    private let bandLo: Int
    private let bandHi: Int
    private let noiseLo: Int
    private let noiseHi: Int
    private let lobe: Int
    private let minSnr: Double
    private let impactLo: Int
    private let impactHi: Int

    private var pending: [Float] = []
    private var hzValues: [Double] = []
    private var impactDbValues: [Double] = []
    private var droppedCount: Int = 0

    /// Latest instantaneous dominant frequency (NaN if no tone stands out).
    private(set) var latestDominantHz: Double = .nan
    /// Latest impact-band power in dB.
    private(set) var latestImpactDb: Double = ImpactConfig.floorDb

    init(sampleRate: Double) throws {
        guard sampleRate / 2.0 > TrackConfig.bandHiHz else {
            throw ToneTrackerError.sampleRateTooLow(sampleRate)
        }
        let winLen = Int((TrackConfig.windowMs * sampleRate / 1000.0).rounded())
        let hopLen = Int((TrackConfig.hopMs * sampleRate / 1000.0).rounded())
        self.sampleRate = sampleRate
        self.windowLength = winLen
        self.hopSamples = hopLen
        self.hopMs = (Double(hopLen) / sampleRate) * 1000.0

        let size = nextPow2(winLen * TrackConfig.padFactor)
        let log2Size = vDSP_Length(log2(Double(size)).rounded())
        self.fftSize = size
        self.log2n = log2Size
        guard let setup = vDSP_create_fftsetupD(log2Size, FFTRadix(kFFTRadix2)) else {
            fatalError("Failed to create vDSP FFT setup for size \(size)")
        }
        self.fftSetup = setup

        self.taper = (0..<winLen).map { i in
            0.5 - 0.5 * cos(2.0 * .pi * Double(i) / Double(winLen))
        }
        self.re = [Double](repeating: 0, count: size)
        self.im = [Double](repeating: 0, count: size)
        self.power = [Double](repeating: 0, count: size / 2)

        let toBin: (Double) -> Int = { hz in Int((hz * Double(size) / sampleRate).rounded()) }
        let top = size / 2 - 1
        self.bandLo = toBin(TrackConfig.bandLoHz)
        self.bandHi = min(top - 1, toBin(TrackConfig.bandHiHz))
        self.noiseLo = min(toBin(TrackConfig.noiseLoHz), self.bandLo - 1)
        self.noiseHi = min(top, toBin(TrackConfig.noiseHiHz))
        self.lobe = Int(ceil(2.0 * Double(size) / Double(self.windowLength))) + 2
        self.noiseScratch = [Double](repeating: 0, count: self.noiseHi - self.noiseLo + 1)
        self.minSnr = pow(10.0, TrackConfig.minSnrDb / 10.0)
        self.impactLo = toBin(ImpactConfig.bandLoHz)
        self.impactHi = toBin(ImpactConfig.bandHiHz)
    }

    deinit {
        vDSP_destroy_fftsetupD(fftSetup)
    }

    func push(_ samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        pending.append(contentsOf: samples)
        processPending()
    }

    func push(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        pending.append(contentsOf: samples)
        processPending()
    }

    private func processPending() {
        var at = 0
        let count = pending.count
        while at + windowLength <= count {
            let dominant = analyse(pending, at: at)
            hzValues.append(dominant)
            latestDominantHz = dominant
            at += hopSamples
        }
        if at > 0 {
            if at >= count {
                pending.removeAll(keepingCapacity: true)
            } else {
                pending.removeFirst(at)
            }
        }
    }

    /// Forget everything older than the newest `seconds`. Keeps timestamps absolute.
    func trim(seconds: Double) {
        let keep = Int(ceil(seconds * 1000.0 / hopMs))
        let drop = hzValues.count - keep
        if drop > 0 {
            hzValues.removeFirst(drop)
            impactDbValues.removeFirst(drop)
            droppedCount += drop
        }
    }

    func reset() {
        pending.removeAll(keepingCapacity: true)
        hzValues.removeAll(keepingCapacity: true)
        impactDbValues.removeAll(keepingCapacity: true)
        droppedCount = 0
        latestDominantHz = .nan
        latestImpactDb = ImpactConfig.floorDb
    }

    func track() -> ToneTrack {
        ToneTrack(
            hz: hzValues,
            impactDb: impactDbValues,
            hopMs: hopMs,
            startMs: Double(droppedCount) * hopMs + (Double(windowLength) / 2.0 / sampleRate) * 1000.0
        )
    }

    private func analyse(_ x: [Float], at: Int) -> Double {
        // Fill zero-padded buffers with windowed samples.
        for i in 0..<windowLength {
            re[i] = Double(x[at + i]) * taper[i]
            im[i] = 0
        }
        for i in windowLength..<fftSize {
            re[i] = 0
            im[i] = 0
        }

        // Unscaled forward complex FFT via Accelerate vDSP (matches OSSTagLab FFT.forward).
        re.withUnsafeMutableBufferPointer { reBuf in
            im.withUnsafeMutableBufferPointer { imBuf in
                var split = DSPDoubleSplitComplex(realp: reBuf.baseAddress!, imagp: imBuf.baseAddress!)
                vDSP_fft_zipD(fftSetup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
            }
        }

        // Broadband impact energy (2-8 kHz).
        var low = 0.0
        for k in impactLo...impactHi {
            let rv = re[k]
            let iv = im[k]
            low += rv * rv + iv * iv
        }
        let impDb = low > 0 ? max(ImpactConfig.floorDb, 10.0 * log10(low)) : ImpactConfig.floorDb
        impactDbValues.append(impDb)
        latestImpactDb = impDb

        // Noise & tag band power.
        for k in noiseLo...noiseHi {
            let rv = re[k]
            let iv = im[k]
            power[k] = rv * rv + iv * iv
        }

        var peak = bandLo
        for k in bandLo...bandHi {
            if power[k] > power[peak] { peak = k }
        }

        // Reject out-of-band leakage.
        for k in noiseLo...noiseHi {
            if (k < bandLo || k > bandHi) && power[k] > power[peak] {
                return .nan
            }
        }

        var n = 0
        for k in noiseLo...noiseHi {
            if abs(k - peak) > lobe {
                noiseScratch[n] = power[k]
                n += 1
            }
        }
        let floor = computeMedian(noiseScratch[0..<n])
        if !(power[peak] > floor * minSnr) || power[peak] == 0 {
            return .nan
        }

        // Parabolic interpolation on log power around peak bin.
        let a = log(power[peak - 1] > 0 ? power[peak - 1] : Double.leastNonzeroMagnitude)
        let b = log(power[peak])
        let c = log(power[peak + 1] > 0 ? power[peak + 1] : Double.leastNonzeroMagnitude)
        let curve = a - 2.0 * b + c
        let shift = curve == 0 ? 0 : max(-0.5, min(0.5, (0.5 * (a - c)) / curve))
        return ((Double(peak) + shift) * sampleRate) / Double(fftSize)
    }
}

enum UltrasonicDecoder {
    private struct RangeSpan {
        var from: Int
        var to: Int
    }

    private struct RestRun {
        let from: Int
        let to: Int
        let hz: Double
    }

    private struct RawFrame {
        let at: Int
        let symbols: [Int?]
    }

    private struct Blip {
        let at: Int
        let ms: Double
        let offsetHz: Double
    }

    static func decode(samples: [Float], sampleRate: Double) throws -> [TagEvent] {
        let tracker = try ToneTracker(sampleRate: sampleRate)
        tracker.push(samples)
        return classify(tracker.track())
    }

    static func isOtherFrame(_ a: [Int?], _ b: [Int?]) -> Bool {
        var differing = 0
        let count = min(a.count, b.count)
        for s in 0..<count {
            if let sa = a[s], let sb = b[s], sa != sb {
                differing += 1
            }
        }
        return differing >= TagProtocol.frameChangeSymbols
    }

    static func isOtherFrame(_ a: [Int], _ b: [Int]) -> Bool {
        var differing = 0
        let count = min(a.count, b.count)
        for s in 0..<count where a[s] != b[s] {
            differing += 1
        }
        return differing >= TagProtocol.frameChangeSymbols
    }

    static func formatSymbols(_ symbols: [Int]) -> String {
        symbols.map { s in
            if s > 0 { return "+\(s)" }
            if s < 0 { return "−\(-s)" }
            return "0"
        }.joined(separator: " ")
    }

    static func formatSymbolsASCII(_ symbols: [Int]) -> String {
        symbols.map { s in
            if s > 0 { return "+\(s)" }
            return "\(s)"
        }.joined(separator: " ")
    }

    static func formatKHz(_ hz: Double) -> String {
        String(format: "%.3f kHz", hz / 1000.0)
    }

    static func classify(_ track: ToneTrack) -> [TagEvent] {
        var events: [TagEvent] = []
        let impacts = findImpacts(track)
        for burst in findBursts(track) {
            let runs = findRestRuns(track, burst: burst)
            var from = 0
            var start = burst.from
            if runs.isEmpty { continue }
            for i in 1...runs.count {
                let moved = i < runs.count && abs(runs[i].hz - runs[from].hz) > ClassifyConfig.restChangeHz
                if i == runs.count || moved {
                    let end = i < runs.count ? runs[i].from : burst.to
                    events.append(contentsOf: classifySegment(track, runs: Array(runs[from..<i]), start: start, end: end, impacts: impacts))
                    from = i
                    start = end
                }
            }
        }
        events.append(contentsOf: impacts.map { .impact($0) })
        return events.sorted { $0.startMs < $1.startMs }
    }

    private static func findImpacts(_ track: ToneTrack) -> [ImpactEvent] {
        let impactDb = track.impactDb
        let hopMs = track.hopMs
        let startMs = track.startMs
        guard !impactDb.isEmpty else { return [] }

        let audible = impactDb.filter { $0 > ImpactConfig.floorDb }
        guard Double(audible.count) >= Double(impactDb.count) * ImpactConfig.minAudibleShare else {
            return []
        }

        let floor = computeMedian(audible)
        let threshold = floor + ImpactConfig.riseDb
        var loud: [(from: Int, to: Int, peak: Double)] = []
        for i in 0..<impactDb.count {
            if impactDb[i] < threshold { continue }
            if let last = loud.last, Double(i - last.to) * hopMs <= ImpactConfig.mergeMs {
                loud[loud.count - 1].to = i + 1
                loud[loud.count - 1].peak = max(last.peak, impactDb[i])
            } else {
                loud.append((from: i, to: i + 1, peak: impactDb[i]))
            }
        }

        return loud
            .filter { Double($0.to - $0.from) * hopMs <= ImpactConfig.maxMs }
            .map { s in
                ImpactEvent(
                    startMs: startMs + Double(s.from) * hopMs,
                    endMs: startMs + Double(s.to) * hopMs,
                    riseDb: s.peak - floor
                )
            }
    }

    private static func findBursts(_ track: ToneTrack) -> [RangeSpan] {
        let hz = track.hz
        let hopMs = track.hopMs
        let bridge = ClassifyConfig.bridgeGapMs / hopMs
        var bursts: [RangeSpan] = []
        var from = -1
        var last = -1

        for i in 0...hz.count {
            let live = i < hz.count && !hz[i].isNaN
            if live {
                if from < 0 { from = i }
                last = i
            } else if from >= 0 && (i == hz.count || Double(i - last) > bridge) {
                if Double(last + 1 - from) * hopMs >= ClassifyConfig.minBurstMs {
                    bursts.append(RangeSpan(from: from, to: last + 1))
                }
                from = -1
            }
        }
        return bursts
    }

    private static func findRestRuns(_ track: ToneTrack, burst: RangeSpan) -> [RestRun] {
        let hz = track.hz
        let hopMs = track.hopMs
        let minHops = ClassifyConfig.minRestRunMs / hopMs
        var runs: [RestRun] = []
        var from = -1
        var sum = 0.0

        let close: (Int) -> Void = { to in
            if from >= 0 && Double(to - from) >= minHops {
                runs.append(RestRun(from: from, to: to, hz: computeMedian(hz[from..<to])))
            }
            from = -1
        }

        for i in burst.from..<burst.to {
            let v = hz[i]
            if v.isNaN {
                close(i)
            } else if from >= 0 && abs(v - sum / Double(i - from)) <= ClassifyConfig.steadyToleranceHz {
                sum += v
            } else {
                close(i)
                from = i
                sum = v
            }
        }
        close(burst.to)
        return runs
    }

    private static func readFrame(_ track: ToneTrack, from: Int, restHz: Double) -> [Int?] {
        let hz = track.hz
        let hopMs = track.hopMs
        var symbols: [Int?] = []
        symbols.reserveCapacity(TagProtocol.symbolsPerFrame)

        for s in 0..<TagProtocol.symbolsPerFrame {
            let slotMs = Double(s) * TagProtocol.slotMs
            let lo = from + Int(((slotMs + ClassifyConfig.slotReadFromMs) / hopMs).rounded())
            let hi = from + Int(((slotMs + ClassifyConfig.slotReadToMs) / hopMs).rounded())
            var heard: [Double] = []
            let upper = min(hi, hz.count)
            if lo < upper {
                for i in max(0, lo)..<upper where !hz[i].isNaN {
                    heard.append(hz[i] - restHz)
                }
            }
            let offset = computeMedian(heard)
            if offset.isNaN {
                symbols.append(nil)
                continue
            }
            let step = Int((offset / TagProtocol.gridHz).rounded())
            let readable = Double(heard.count) >= Double(hi - lo) * ClassifyConfig.minSlotFill &&
                abs(offset - Double(step) * TagProtocol.gridHz) <= ClassifyConfig.maxGridErrorHz
            symbols.append(readable && step != 0 ? step : nil)
        }
        return symbols
    }

    private static func symbolOverlap(_ track: ToneTrack, from: Int, restHz: Double) -> Int {
        let hz = track.hz
        let hopMs = track.hopMs
        var total = 0

        for s in 0..<TagProtocol.symbolsPerFrame {
            let slotMs = Double(s) * TagProtocol.slotMs
            let lo = from + Int(((slotMs + ClassifyConfig.symbolCoreFromMs) / hopMs).rounded())
            let hi = from + Int(((slotMs + ClassifyConfig.symbolCoreToMs) / hopMs).rounded())
            var onStep: [Int: Int] = [:]
            var most = 0
            let startIdx = max(lo, 0)
            let endIdx = min(hi, hz.count)
            if startIdx < endIdx {
                for i in startIdx..<endIdx {
                    let offset = hz[i] - restHz
                    if offset.isNaN { continue }
                    let step = Int((offset / TagProtocol.gridHz).rounded())
                    if step == 0 || !(abs(offset - Double(step) * TagProtocol.gridHz) <= ClassifyConfig.maxGridErrorHz) {
                        continue
                    }
                    let count = (onStep[step] ?? 0) + 1
                    onStep[step] = count
                    if count > most { most = count }
                }
            }
            total += most
        }
        return total
    }

    private static func readFrameNear(_ track: ToneTrack, near: Int, restHz: Double) -> RawFrame {
        let early = Int((ClassifyConfig.startSearchEarlyMs / track.hopMs).rounded())
        let late = Int((ClassifyConfig.startSearchLateMs / track.hopMs).rounded())
        var at = near
        var best = symbolOverlap(track, from: near, restHz: restHz)

        let maxShift = max(early, late)
        if maxShift >= 1 {
            for shift in 1...maxShift {
                for candidate in [near - shift, near + shift] {
                    if candidate < 0 || candidate < near - early || candidate > near + late {
                        continue
                    }
                    let overlap = symbolOverlap(track, from: candidate, restHz: restHz)
                    if overlap > best {
                        best = overlap
                        at = candidate
                    }
                }
            }
        }
        return RawFrame(at: at, symbols: readFrame(track, from: at, restHz: restHz))
    }

    private static func measurePeriod(sections: [[RawFrame]], hopMs: Double) -> Double {
        let nominal = ClassifyConfig.fillPeriodMs / hopMs
        var hops = 0.0
        var periods = 0
        for found in sections where found.count >= 2 {
            for i in 1..<found.count {
                let gap = Double(found[i].at - found[i - 1].at)
                let count = Int((gap / nominal).rounded())
                if count >= 1 && abs(gap / Double(count) - nominal) <= ClassifyConfig.periodToleranceMs / hopMs {
                    hops += gap
                    periods += count
                }
            }
        }
        return periods >= ClassifyConfig.minPeriodsMeasured ? hops / Double(periods) : nominal
    }

    private static func fillFrames(
        _ track: ToneTrack,
        found: [RawFrame],
        from: Int,
        to: Int,
        restHz: Double,
        tapsAt: [Double]
    ) -> [RawFrame] {
        let hopMs = track.hopMs
        let frameHops = (Double(TagProtocol.symbolsPerFrame - 1) * TagProtocol.slotMs + TagProtocol.symbolMs) / hopMs
        let innerTaps = tapsAt.filter { $0 > Double(from) && $0 < Double(to) }.sorted()
        var edges: [Double] = [Double(from)]
        edges.append(contentsOf: innerTaps)
        edges.append(Double(to))

        var sections: [[RawFrame]] = []
        for k in 0..<(edges.count - 1) {
            let lo = edges[k]
            let hi = edges[k + 1]
            sections.append(found.filter { Double($0.at) >= lo && Double($0.at) < hi })
        }

        let period = measurePeriod(sections: sections, hopMs: hopMs)
        var all = found

        for k in 0..<sections.count {
            let anchors = sections[k]
            guard !anchors.isEmpty else { continue }
            var expected = Set<Int>()
            for anchor in anchors {
                var at = Double(anchor.at) - period
                while at >= edges[k] {
                    expected.insert(Int(at.rounded()))
                    at -= period
                }
                at = Double(anchor.at) + period
                while at < edges[k + 1] && at + frameHops <= Double(to) {
                    expected.insert(Int(at.rounded()))
                    at += period
                }
            }

            for at in expected.sorted() {
                guard let anchor = anchors.min(by: { abs($0.at - at) < abs($1.at - at) }) else { continue }
                let steps = Int((Double(at - anchor.at) / period).rounded())
                if steps == 0 || Int((Double(anchor.at) + Double(steps) * period).rounded()) != at {
                    continue
                }
                if all.contains(where: { Double(abs($0.at - at)) < period / 2.0 }) {
                    continue
                }
                let frame = readFrameNear(track, near: at, restHz: restHz)
                let heard = frame.symbols.compactMap { $0 }.count
                if heard >= ClassifyConfig.minSymbolsHeard {
                    all.append(frame)
                }
            }
        }

        return all.sorted { $0.at < $1.at }
    }

    private static func consensus(_ reads: [[Int?]]) -> [Int?] {
        var symbols: [Int?] = []
        symbols.reserveCapacity(TagProtocol.symbolsPerFrame)
        for s in 0..<TagProtocol.symbolsPerFrame {
            var votes: [Int: Int] = [:]
            for read in reads {
                if s < read.count, let step = read[s] {
                    votes[step, default: 0] += 1
                }
            }
            let winner = votes.max { a, b in
                if a.value != b.value { return a.value < b.value }
                return a.key > b.key
            }
            symbols.append(winner?.key)
        }
        return symbols
    }

    private static func voteFrames(_ reads: [[Int?]]) -> (symbols: [Int], repeats: Int)? {
        let raw = consensus(reads)
        if raw.contains(where: { $0 == nil }) { return nil }
        let symbols = raw.compactMap { $0 }
        let repeats = reads.filter { read in
            let contradicts = zip(read, symbols).contains { r, sym in r != nil && r != sym }
            let missed = read.filter { $0 == nil }.count
            return !contradicts && missed <= ClassifyConfig.maxMissedSymbols
        }.count
        return (symbols, repeats)
    }

    private static func splitByContent(_ frames: [RawFrame], tapsAt: [Double]) -> [[RawFrame]] {
        var runs: [[RawFrame]] = []
        for frame in frames {
            if let lastRun = runs.last,
               let prevFrame = lastRun.last {
                let tapped = tapsAt.contains { $0 > Double(prevFrame.at) && $0 <= Double(frame.at) }
                let runConsensus = consensus(lastRun.map { $0.symbols })
                if !tapped && !isOtherFrame(frame.symbols, runConsensus) {
                    runs[runs.count - 1].append(frame)
                    continue
                }
            }
            runs.append([frame])
        }

        var merged: [[RawFrame]] = []
        for run in runs {
            if let last = merged.last {
                let runConsensus = consensus(run.map { $0.symbols })
                let lastConsensus = consensus(last.map { $0.symbols })
                if run.count < 2 || last.count < 2 || !isOtherFrame(runConsensus, lastConsensus) {
                    merged[merged.count - 1].append(contentsOf: run)
                    continue
                }
            }
            merged.append(run)
        }
        return merged
    }

    private static func medianInterval(_ starts: [Double]) -> Double? {
        guard starts.count >= 2 else { return nil }
        let diffs = (1..<starts.count).map { starts[$0] - starts[$0 - 1] }
        return computeMedian(diffs)
    }

    private static func classifySegment(
        _ track: ToneTrack,
        runs: [RestRun],
        start: Int,
        end: Int,
        impacts: [ImpactEvent]
    ) -> [TagEvent] {
        let hz = track.hz
        let hopMs = track.hopMs
        let startMs = track.startMs
        let restHz = computeMedian(runs.map { $0.hz })
        let time: (Int) -> Double = { hop in startMs + Double(hop) * hopMs }
        let segStart = runs[0].from

        var frames: [RawFrame] = []
        var blips: [Blip] = []

        for r in -1..<runs.count {
            let gapFrom = r < 0 ? start : runs[r].to
            let gapTo = (r + 1 < runs.count) ? runs[r + 1].from : end
            var first = -1
            var last = -1
            var offsets: [Double] = []
            if gapFrom < gapTo {
                for i in gapFrom..<gapTo {
                    let off = hz[i] - restHz
                    if !off.isNaN && abs(off) > ClassifyConfig.departureHz {
                        if first < 0 { first = i }
                        last = i
                        offsets.append(off)
                    }
                }
            }
            if first < 0 { continue }
            let lengthMs = Double(last + 1 - first) * hopMs
            if lengthMs >= ClassifyConfig.frameMinMs && lengthMs <= ClassifyConfig.frameMaxMs {
                frames.append(readFrameNear(track, near: first, restHz: restHz))
            } else if lengthMs >= ClassifyConfig.blipMinMs && lengthMs <= ClassifyConfig.blipMaxMs {
                blips.append(Blip(at: first, ms: lengthMs, offsetHz: computeMedian(offsets)))
            }
        }

        let tapsAt = impacts.map { ($0.startMs - startMs) / hopMs }
        if !frames.isEmpty {
            frames = fillFrames(track, found: frames, from: start, to: end, restHz: restHz, tapsAt: tapsAt)
        }

        var events: [TagEvent] = []
        var minHop = segStart
        for f in frames where f.at < minHop { minHop = f.at }
        for b in blips where b.at < minHop { minHop = b.at }
        let spanStart = time(minHop)
        let spanEnd = time(end)

        let frameRuns = frames.isEmpty ? [] : splitByContent(frames, tapsAt: tapsAt)
        for (k, run) in frameRuns.enumerated() {
            guard let vote = voteFrames(run.map { $0.symbols }), vote.repeats > 0 else { continue }
            events.append(.frames(FramesEvent(
                startMs: k == 0 ? spanStart : time(run[0].at),
                endMs: k + 1 < frameRuns.count ? time(frameRuns[k + 1][0].at) : spanEnd,
                restHz: restHz,
                symbols: vote.symbols,
                repeats: vote.repeats,
                frames: run.count,
                periodMs: medianInterval(run.map { time($0.at) })
            )))
        }

        if blips.count >= ClassifyConfig.minHopBlips {
            let starts = blips.map { time($0.at) }
            if let period = medianInterval(starts) {
                let intervals = (1..<starts.count).map { starts[$0] - starts[$0 - 1] }
                let regular = intervals.filter { abs($0 - period) <= period * ClassifyConfig.hopIntervalTolerance }
                if Double(regular.count) >= Double(intervals.count) * ClassifyConfig.hopRegularity {
                    events.append(.hop(HopEvent(
                        startMs: spanStart,
                        endMs: spanEnd,
                        restHz: restHz,
                        offsetHz: computeMedian(blips.map { $0.offsetHz }),
                        periodMs: period,
                        hops: blips.count
                    )))
                }
            }
        }

        let hasRealHop = blips.contains {
            $0.ms >= ClassifyConfig.realHopMinMs && abs($0.offsetHz) >= ClassifyConfig.realHopMinHz
        }
        if events.isEmpty && !hasRealHop {
            let toneEnd = runs[runs.count - 1].to
            let steadyHops = runs.reduce(0) { $0 + ($1.to - $1.from) }
            let longEnough = Double(toneEnd - segStart) * hopMs >= ClassifyConfig.minToneMs
            if longEnough && Double(steadyHops) >= Double(toneEnd - segStart) * ClassifyConfig.minToneSteadiness {
                events.append(.tone(ToneEvent(
                    startMs: time(segStart),
                    endMs: time(toneEnd),
                    hz: restHz
                )))
            }
        }

        return events
    }
}
