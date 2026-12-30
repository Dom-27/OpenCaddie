import XCTest
@testable import OpenCaddie

final class UltrasonicDecoderTests: XCTestCase {
    private let sr: Double = 48_000
    private let amp: Float = 0.05
    private let noiseRms: Float = 0.0005

    private let putterRest: Double = 17_920
    private let putterSymbols: [Int] = [-4, -2, -1, -3, -1, 1]
    private let putterSecondSymbols: [Int] = [1, 3, 4, 2, 4, -1]
    private let wedgeRest: Double = 17_830
    private let wedgeSymbols: [Int] = [1, 3, 4, -3, 4, -3]
    private let iron9Rest: Double = 17_910
    private let iron9Symbols: [Int] = [4, -1, -2, 1, -4, -3]

    private func wrap(_ signal: [Float], sampleRate: Double = 48_000, noiseRms: Float = 0.0005) -> [Float] {
        let gap = TagSynthesizer.silence(sampleRate: sampleRate, ms: 150)
        return TagSynthesizer.addNoise(gap + signal + gap, rms: noiseRms, seed: 7)
    }

    private func loadFixture(_ name: String) throws -> [TagEvent] {
        let bundle = Bundle(for: Self.self)
        guard let url = bundle.url(forResource: name, withExtension: "wav", subdirectory: "Fixtures/osstaglab") else {
            throw NSError(domain: "OpenCaddieTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing fixture \(name).wav"])
        }
        let wav = try WavCodec.decode(url: url)
        return try UltrasonicDecoder.decode(samples: wav.samples, sampleRate: Double(wav.sampleRate))
    }

    func testSyntheticPutterFrames48kHz() throws {
        let audio = wrap(TagSynthesizer.synthFrames(sampleRate: sr, restHz: putterRest, symbols: putterSymbols, repeats: 10, amplitude: amp))
        let events = try UltrasonicDecoder.decode(samples: audio, sampleRate: sr)
        XCTAssertEqual(events.count, 1)
        guard case .frames(let e) = events[0] else { return XCTFail("Expected frames event") }
        XCTAssertEqual(e.symbols, putterSymbols)
        XCTAssertGreaterThanOrEqual(e.repeats, 8)
        XCTAssertLessThanOrEqual(abs(e.restHz - putterRest), 15)
        XCTAssertLessThanOrEqual(abs((e.periodMs ?? 0) - TagProtocol.framePeriodMs), 2)
    }

    func testSyntheticIron9FramesAndHop() throws {
        let frames = TagSynthesizer.synthFrames(sampleRate: sr, restHz: iron9Rest, symbols: iron9Symbols, repeats: 8, amplitude: amp)
        let hop = TagSynthesizer.synthHop(sampleRate: sr, restHz: 18_910, offsetHz: 400, periodMs: 60.7, hops: 20, amplitude: amp)
        let events = try UltrasonicDecoder.decode(samples: wrap(frames + hop), sampleRate: sr)

        let frameEvents = events.compactMap { if case .frames(let e) = $0 { return e }; return nil }
        let hopEvents = events.compactMap { if case .hop(let e) = $0 { return e }; return nil }
        XCTAssertEqual(frameEvents.count, 1)
        XCTAssertEqual(frameEvents[0].symbols, iron9Symbols)
        XCTAssertEqual(hopEvents.count, 1)
        XCTAssertLessThanOrEqual(abs(hopEvents[0].offsetHz - 400), 40)
        XCTAssertLessThanOrEqual(abs(hopEvents[0].periodMs - 60.7), 1.5)
    }

    func testSyntheticWakeToneAndOutOfBandRejection() throws {
        let wake = wrap(TagSynthesizer.synthTone(sampleRate: sr, hz: 18_728, ms: 320, amplitude: amp))
        let events = try UltrasonicDecoder.decode(samples: wake, sampleRate: sr)
        XCTAssertEqual(events.count, 1)
        guard case .tone(let t) = events[0] else { return XCTFail("Expected tone event") }
        XCTAssertLessThanOrEqual(abs(t.hz - 18_728), 10)

        let lowOutOfBand = wrap(TagSynthesizer.synthTone(sampleRate: sr, hz: 16_300, ms: 320, amplitude: amp))
        XCTAssertTrue(try UltrasonicDecoder.decode(samples: lowOutOfBand, sampleRate: sr).isEmpty)

        let highOutOfBand = wrap(TagSynthesizer.synthTone(sampleRate: sr, hz: 21_100, ms: 320, amplitude: amp))
        XCTAssertTrue(try UltrasonicDecoder.decode(samples: highOutOfBand, sampleRate: sr).isEmpty)
    }

    func testSynthetic44100HzPutter() throws {
        let sr44 = 44_100.0
        let audio = wrap(TagSynthesizer.synthFrames(sampleRate: sr44, restHz: putterRest, symbols: putterSymbols, repeats: 10, amplitude: amp), sampleRate: sr44)
        let events = try UltrasonicDecoder.decode(samples: audio, sampleRate: sr44)
        guard case .frames(let e) = events.first else { return XCTFail("Expected frames at 44.1 kHz") }
        XCTAssertEqual(e.symbols, putterSymbols)
    }

    func testBroadbandClicksEmitImpacts() throws {
        var x = TagSynthesizer.addNoise(TagSynthesizer.silence(sampleRate: sr, ms: 1000), rms: noiseRms, seed: 7)
        for at in [10_000, 22_000, 31_000, 40_500] { x[at] = 0.5 }
        let events = try UltrasonicDecoder.decode(samples: x, sampleRate: sr)
        XCTAssertEqual(events.count, 4)
        XCTAssertTrue(events.allSatisfy { $0.kindName == "impact" })
    }

    func testStreamingAndTrimPreserveTimestamps() throws {
        let audio = wrap(TagSynthesizer.silence(sampleRate: sr, ms: 1000) + TagSynthesizer.synthTone(sampleRate: sr, hz: 18_728, ms: 320, amplitude: amp))
        let full = try UltrasonicDecoder.decode(samples: audio, sampleRate: sr)

        let tracker = try ToneTracker(sampleRate: sr)
        var offset = 0
        let chunk = 2048
        while offset < audio.count {
            let end = min(audio.count, offset + chunk)
            tracker.push(Array(audio[offset..<end]))
            offset = end
        }
        tracker.trim(seconds: 0.6)
        let trimmed = UltrasonicDecoder.classify(tracker.track())

        XCTAssertEqual(full.first?.kindName, "tone")
        XCTAssertEqual(trimmed.first?.kindName, "tone")
        if let f = full.first, let t = trimmed.first {
            XCTAssertLessThanOrEqual(abs(t.startMs - f.startMs), tracker.hopMs)
        }
    }

    func testLowSampleRateRejected() {
        XCTAssertThrowsError(try ToneTracker(sampleRate: 32_000))
    }

    // MARK: - Real OSSTagLab WAV Fixtures (MIT)

    func testFixturePutterFrames() throws {
        let events = try loadFixture("putter-frames")
        let frames = events.compactMap { if case .frames(let e) = $0 { return e }; return nil }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].symbols, putterSymbols)
        XCTAssertGreaterThanOrEqual(frames[0].frames, 10)
        XCTAssertGreaterThanOrEqual(frames[0].repeats, 6)
        XCTAssertLessThan(abs(frames[0].restHz - 17_918), 15)
    }

    func testFixtureIron9Frames() throws {
        let events = try loadFixture("iron9-frames")
        let frames = events.compactMap { if case .frames(let e) = $0 { return e }; return nil }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].symbols, iron9Symbols)
        XCTAssertGreaterThanOrEqual(frames[0].frames, 12)
        XCTAssertGreaterThanOrEqual(frames[0].repeats, 10)
        XCTAssertLessThan(abs(frames[0].restHz - 17_909), 15)
    }

    func testFixtureIron9FramesHop() throws {
        let events = try loadFixture("iron9-frames-hop")
        let frames = events.compactMap { if case .frames(let e) = $0 { return e }; return nil }
        let hops = events.compactMap { if case .hop(let e) = $0 { return e }; return nil }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].symbols, iron9Symbols)
        XCTAssertEqual(hops.count, 1)
        XCTAssertLessThanOrEqual(abs(hops[0].restHz - 18_900), 15)
        XCTAssertLessThanOrEqual(abs(hops[0].offsetHz - 405), 30)
        XCTAssertLessThanOrEqual(abs(hops[0].periodMs - 60.7), 1.5)
    }

    func testFixtureSandwedgeFramesTone() throws {
        let events = try loadFixture("sandwedge-frames-tone")
        let frames = events.compactMap { if case .frames(let e) = $0 { return e }; return nil }
        let tones = events.compactMap { if case .tone(let e) = $0 { return e }; return nil }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].symbols, wedgeSymbols)
        XCTAssertEqual(tones.count, 1)
        XCTAssertLessThanOrEqual(abs(tones[0].hz - 18_730), 15)
    }

    func testFixtureSandwedgeHop() throws {
        let events = try loadFixture("sandwedge-hop")
        let hops = events.compactMap { if case .hop(let e) = $0 { return e }; return nil }
        XCTAssertEqual(hops.count, 1)
        XCTAssertLessThanOrEqual(abs(hops[0].restHz - 18_831), 15)
        XCTAssertLessThanOrEqual(abs(hops[0].offsetHz - 300), 30)
        XCTAssertLessThanOrEqual(abs(hops[0].periodMs - 122), 1.5)
    }

    func testFixturePutterTwoFramesAndTap() throws {
        let events = try loadFixture("putter-two-frames")
        let frames = events.compactMap { if case .frames(let e) = $0 { return e }; return nil }
        let taps = events.compactMap { if case .impact(let e) = $0 { return e }; return nil }
        XCTAssertEqual(frames.map(\.symbols), [putterSymbols, putterSecondSymbols])
        XCTAssertEqual(taps.count, 1)
        XCTAssertLessThan(taps[0].startMs, frames[1].startMs)

        let reading = ReadingTracker.merge(prev: .empty, events: events)
        XCTAssertEqual(reading.frames?.symbols, putterSymbols)
        XCTAssertEqual(reading.hitFrames?.symbols, putterSecondSymbols)
        XCTAssertNotNil(reading.impact)
    }

    func testFixturePutterTapHitReturn() throws {
        let events = try loadFixture("putter-tap-hit-return")
        let frames = events.compactMap { if case .frames(let e) = $0 { return e }; return nil }
        let taps = events.compactMap { if case .impact(let e) = $0 { return e }; return nil }
        XCTAssertEqual(frames.map(\.symbols), [putterSymbols, putterSecondSymbols, putterSecondSymbols, putterSymbols])
        XCTAssertEqual(taps.count, 1)
    }

    func testFixtureRoomNoiseSilent() throws {
        let events = try loadFixture("room-noise")
        XCTAssertTrue(events.isEmpty)
    }
}
