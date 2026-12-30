import Foundation

/// Deterministic Arccos tag signal synthesizer matching OSSTagLab web/tag-synth.js.
/// Used for unit testing and optional in-app decoder diagnostics.
enum TagSynthesizer {
    private static let fadeMs: Double = 5

    private struct Segment {
        let hz: Double
        let fromMs: Double
        let toMs: Double
    }

    static func silence(sampleRate: Double, ms: Double) -> [Float] {
        [Float](repeating: 0, count: Int((ms * sampleRate / 1000.0).rounded()))
    }

    static func synthTone(sampleRate: Double, hz: Double, ms: Double, amplitude: Float = 0.05) -> [Float] {
        let total = Int((ms * sampleRate / 1000.0).rounded())
        return render(sampleRate: sampleRate, segments: [Segment(hz: hz, fromMs: 0, toMs: ms)], totalSamples: total, amplitude: amplitude)
    }

    static func synthFrames(sampleRate: Double, restHz: Double, symbols: [Int], repeats: Int, amplitude: Float = 0.05) -> [Float] {
        var segments: [Segment] = []
        for r in 0..<repeats {
            let baseMs = Double(r) * TagProtocol.framePeriodMs
            for (s, step) in symbols.enumerated() {
                let slotStart = baseMs + Double(s) * TagProtocol.slotMs
                let symEnd = slotStart + TagProtocol.symbolMs
                let slotEnd = slotStart + TagProtocol.slotMs
                segments.append(Segment(hz: restHz + Double(step) * TagProtocol.gridHz, fromMs: slotStart, toMs: symEnd))
                segments.append(Segment(hz: restHz, fromMs: symEnd, toMs: slotEnd))
            }
            let usedMs = Double(symbols.count) * TagProtocol.slotMs
            let frameEnd = baseMs + TagProtocol.framePeriodMs
            if usedMs < TagProtocol.framePeriodMs {
                segments.append(Segment(hz: restHz, fromMs: baseMs + usedMs, toMs: frameEnd))
            }
        }
        let totalMs = Double(repeats) * TagProtocol.framePeriodMs
        let total = Int((totalMs * sampleRate / 1000.0).rounded())
        return render(sampleRate: sampleRate, segments: segments, totalSamples: total, amplitude: amplitude)
    }

    static func synthHop(sampleRate: Double, restHz: Double, offsetHz: Double, periodMs: Double, hops: Int, amplitude: Float = 0.05) -> [Float] {
        var segments: [Segment] = []
        for h in 0..<hops {
            let start = Double(h) * periodMs
            let hopEnd = start + TagProtocol.hopMs
            let end = start + periodMs
            segments.append(Segment(hz: restHz + offsetHz, fromMs: start, toMs: hopEnd))
            segments.append(Segment(hz: restHz, fromMs: hopEnd, toMs: end))
        }
        let totalMs = Double(hops) * periodMs
        let total = Int((totalMs * sampleRate / 1000.0).rounded())
        return render(sampleRate: sampleRate, segments: segments, totalSamples: total, amplitude: amplitude)
    }

    static func addNoise(_ signal: [Float], rms: Float, seed: UInt64 = 7) -> [Float] {
        var state = seed &+ 0x9E3779B97F4A7C15
        let nextUniform: () -> Double = {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let val = Double(state >> 11) / Double(1 << 53)
            return max(val, 1e-12)
        }
        var out = signal
        var i = 0
        while i < out.count {
            let u1 = nextUniform()
            let u2 = nextUniform()
            let mag = sqrt(-2.0 * log(u1))
            let z0 = mag * cos(2.0 * .pi * u2)
            let z1 = mag * sin(2.0 * .pi * u2)
            out[i] += rms * Float(z0)
            if i + 1 < out.count {
                out[i + 1] += rms * Float(z1)
            }
            i += 2
        }
        return out
    }

    private static func render(sampleRate: Double, segments: [Segment], totalSamples: Int, amplitude: Float) -> [Float] {
        var out = [Float](repeating: 0, count: totalSamples)
        var phase = 0.0
        let twoPi = 2.0 * Double.pi
        for seg in segments {
            let from = max(0, min(totalSamples, Int((seg.fromMs * sampleRate / 1000.0).rounded())))
            let to = max(from, min(totalSamples, Int((seg.toMs * sampleRate / 1000.0).rounded())))
            let step = twoPi * seg.hz / sampleRate
            for i in from..<to {
                out[i] = amplitude * Float(sin(phase))
                phase = (phase + step).truncatingRemainder(dividingBy: twoPi)
            }
        }
        let fade = min(Int((fadeMs * sampleRate / 1000.0).rounded()), totalSamples / 2)
        if fade > 0 {
            for i in 0..<fade {
                let gain = Float(0.5 - 0.5 * cos(Double.pi * Double(i) / Double(fade)))
                out[i] *= gain
                out[totalSamples - 1 - i] *= gain
            }
        }
        return out
    }
}
