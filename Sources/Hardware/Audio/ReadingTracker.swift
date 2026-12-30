import Foundation

// Direct Swift port of OSSGolf OSSTagLab web/reading.js (MIT License).
// Keeps the fullest view of the active club tag as a sliding audio window advances.

struct TagReading: Equatable {
    var frames: FramesEvent?
    var hitFrames: FramesEvent?
    var tone: ToneEvent?
    var hop: HopEvent?
    var impact: ImpactEvent?
    var sinceMs: Double

    static let empty = TagReading(
        frames: nil,
        hitFrames: nil,
        tone: nil,
        hop: nil,
        impact: nil,
        sinceMs: -.infinity
    )

    var isEmpty: Bool {
        frames == nil && tone == nil && hop == nil
    }

    var isFirmFrames: Bool {
        guard let frames else { return false }
        return frames.isSolid && frames.repeats >= ReadingTracker.autoSaveMinRepeats
    }

    var hasHitSignal: Bool {
        hop != nil || hitFrames != nil
    }

    /// Best impact timestamp in ms, falling back to the hit signal start time.
    var hitTimestampMs: Double? {
        if let impact { return impact.startMs }
        if let hitFrames { return hitFrames.startMs }
        if let hop { return hop.startMs }
        return nil
    }

    /// Whether the held wake tone matches a putter (~19.81 kHz, ~1.9 kHz above rest).
    var isLikelyPutterWake: Bool {
        guard let tone else { return false }
        if let frames {
            return (tone.hz - frames.restHz) >= 1500
        }
        return tone.hz >= 19500
    }
}

enum ReadingTracker {
    static let attachBeforeMs: Double = 1500
    static let sameTagGapMs: Double = 600
    static let hitAfterTapMs: Double = 1500
    static let tapSlackMs: Double = 200
    static let wakeToFramesMinMs: Double = 700
    static let wakeToFramesMaxMs: Double = 1200
    static let resumeGapMs: Double = 3000
    static let sameStartMs: Double = 100
    static let autoSaveMinRepeats: Int = 5
    static let hopLeadMs: Double = 100

    static func merge(prev: TagReading, events: [TagEvent]) -> TagReading {
        let current = events.filter { $0.endMs > prev.sinceMs }
        let frameEvents = current.compactMap { if case .frames(let e) = $0 { return e }; return nil }
        let impactEvents = current.compactMap { if case .impact(let e) = $0 { return e }; return nil }
        let toneEvents = current.compactMap { if case .tone(let e) = $0 { return e }; return nil }
        let hopEvents = current.compactMap { if case .hop(let e) = $0 { return e }; return nil }

        let (frames, hitFrames) = pickFrames(
            heldFrames: prev.frames,
            heldHit: prev.hitFrames,
            candidates: frameEvents,
            impacts: impactEvents,
            tones: toneEvents
        )

        let prevWasSolidSame = prev.frames?.isSolid == true &&
            frames != nil &&
            prev.frames!.symbols == frames!.symbols
        let identified = (frames?.isSolid == true) && !prevWasSolidSame
        let sinceMs = identified ? max(prev.sinceMs, frames!.startMs - attachBeforeMs) : prev.sinceMs

        let ownHop: (HopEvent) -> Bool = { e in
            e.endMs > sinceMs &&
                (frames == nil || (e.startMs >= frames!.startMs && e.startMs <= frames!.endMs + sameTagGapMs))
        }
        let heldHop = (prev.hop.map(ownHop) == true) ? prev.hop : nil
        let hop = pickFullest(
            held: heldHop,
            candidates: hopEvents.filter(ownHop),
            startMs: { $0.startMs },
            endMs: { $0.endMs },
            fullness: { Double($0.hops) }
        )

        let ownTone: (ToneEvent) -> Bool = { e in
            guard e.endMs > sinceMs else { return false }
            if isHopOpening(e, hop: hop) { return false }
            if let frames, abs(e.hz - frames.restHz) <= TagProtocol.restMatchHz { return false }
            return true
        }
        let heldTone = (prev.tone.map(ownTone) == true) ? prev.tone : nil
        let tone = pickFullest(
            held: heldTone,
            candidates: toneEvents.filter(ownTone),
            startMs: { $0.startMs },
            endMs: { $0.endMs },
            fullness: { $0.endMs - $0.startMs }
        )

        let hitStartMs = hitFrames?.startMs ?? hop?.startMs
        let impact: ImpactEvent?
        if let hitStartMs {
            let taps = tapsJustBefore(impactEvents, startMs: hitStartMs)
            impact = taps.last ?? prev.impact
        } else {
            impact = nil
        }

        return TagReading(
            frames: frames,
            hitFrames: hitFrames,
            tone: tone,
            hop: hop,
            impact: impact,
            sinceMs: sinceMs
        )
    }

    private static func pickFullest<T>(
        held: T?,
        candidates: [T],
        startMs: (T) -> Double,
        endMs: (T) -> Double,
        fullness: (T) -> Double
    ) -> T? {
        var best = held
        for c in candidates.sorted(by: { startMs($0) < startMs($1) }) {
            if let b = best {
                if startMs(c) >= endMs(b) || fullness(c) > fullness(b) {
                    best = c
                }
            } else {
                best = c
            }
        }
        return best
    }

    private static func sameRest(_ a: FramesEvent, _ b: FramesEvent) -> Bool {
        abs(a.restHz - b.restHz) <= TagProtocol.restMatchHz
    }

    private static func continuesTag(_ held: FramesEvent, _ next: FramesEvent) -> Bool {
        next.startMs >= held.startMs &&
            next.startMs <= held.endMs + sameTagGapMs &&
            sameRest(held, next)
    }

    private static func tapsJustBefore(_ impacts: [ImpactEvent], startMs: Double) -> [ImpactEvent] {
        impacts.filter { $0.startMs <= startMs + tapSlackMs && $0.startMs >= startMs - hitAfterTapMs }
    }

    private static func tapBetween(_ impacts: [ImpactEvent], before: FramesEvent, after: FramesEvent) -> Bool {
        tapsJustBefore(impacts, startMs: after.startMs).contains { $0.startMs > before.startMs }
    }

    private static func toneStartedBetween(_ tones: [ToneEvent], fromMs: Double, toMs: Double) -> Bool {
        tones.contains { $0.startMs > fromMs && $0.startMs < toMs }
    }

    private static func beganAfterTap(_ first: FramesEvent, impacts: [ImpactEvent], tones: [ToneEvent]) -> Bool {
        tapsJustBefore(impacts, startMs: first.startMs).contains {
            !toneStartedBetween(tones, fromMs: $0.startMs, toMs: first.startMs)
        }
    }

    private static func regrows(held: FramesEvent, next: FramesEvent) -> Bool {
        next.startMs <= held.startMs + sameStartMs &&
            next.endMs >= held.endMs &&
            sameRest(held, next) &&
            !UltrasonicDecoder.isOtherFrame(held.symbols, next.symbols)
    }

    private static func isHopOpening(_ tone: ToneEvent, hop: HopEvent?) -> Bool {
        guard let hop else { return false }
        return abs(tone.hz - hop.restHz) <= TagProtocol.restMatchHz &&
            tone.startMs >= hop.startMs - hopLeadMs &&
            tone.startMs < hop.endMs
    }

    private static func pickFrames(
        heldFrames: FramesEvent?,
        heldHit: FramesEvent?,
        candidates: [FramesEvent],
        impacts: [ImpactEvent],
        tones: [ToneEvent]
    ) -> (frames: FramesEvent?, hitFrames: FramesEvent?) {
        var best = heldFrames
        var hit = heldHit

        for c in candidates.sorted(by: { $0.startMs < $1.startMs }) {
            guard var b = best else {
                best = c
                continue
            }
            if var h = hit, c.symbols == h.symbols {
                if c.repeats > h.repeats {
                    let resumed = c.startMs > h.startMs && c.startMs - h.endMs <= resumeGapMs
                    var updated = c
                    if resumed { updated.startMs = h.startMs }
                    h = updated
                    hit = h
                }
                continue
            }
            if regrows(held: b, next: c) {
                best = c
                continue
            }
            if c.symbols == b.symbols {
                let firmer = c.isSolid && !b.isSolid
                if firmer || (c.isSolid == b.isSolid && c.repeats > b.repeats) {
                    let resumed = c.startMs > b.startMs && c.startMs - b.endMs <= resumeGapMs
                    var updated = c
                    if resumed { updated.startMs = b.startMs }
                    best = updated
                } else if c.endMs > b.endMs && c.startMs <= b.endMs + resumeGapMs {
                    b.endMs = c.endMs
                    best = b
                }
                continue
            }

            let earlier = c.startMs < b.startMs ? c : b
            let later = c.startMs < b.startMs ? b : c
            let oneTag = sameRest(b, c) && !toneStartedBetween(tones, fromMs: earlier.startMs, toMs: later.startMs)
            let changed = oneTag && (continuesTag(earlier, later) || tapBetween(impacts, before: earlier, after: later))
            let eitherSolid = c.isSolid || b.isSolid

            if changed && later == b && c.isSolid && b.isSolid && tapBetween(impacts, before: c, after: b) {
                hit = b
                best = c
            } else if changed && later == c && c.isSolid && (b.isSolid || UltrasonicDecoder.isOtherFrame(b.symbols, c.symbols)) {
                if !tapBetween(impacts, before: b, after: c) && beganAfterTap(b, impacts: impacts, tones: tones) {
                    hit = b
                    best = c
                } else {
                    hit = c
                }
            } else if changed && later == c && !eitherSolid && UltrasonicDecoder.isOtherFrame(b.symbols, c.symbols) {
                hit = c
            } else if c.isSolid != b.isSolid {
                if c.isSolid {
                    best = c
                    hit = nil
                }
            } else if c.startMs >= b.startMs {
                best = c
                hit = nil
            }
        }
        return (best, hit)
    }
}
