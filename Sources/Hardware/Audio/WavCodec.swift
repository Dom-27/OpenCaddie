import Foundation

enum WavError: Error, LocalizedError {
    case invalidHeader
    case truncatedChunk(String)
    case missingChunk(String)
    case unsupportedFormat(tag: UInt16, bits: UInt16)

    var errorDescription: String? {
        switch self {
        case .invalidHeader: return "Not a valid RIFF/WAVE file."
        case .truncatedChunk(let id): return "Chunk '\(id)' is truncated."
        case .missingChunk(let id): return "Missing '\(id)' chunk."
        case .unsupportedFormat(let tag, let bits): return "Unsupported WAV format (tag \(tag), \(bits)-bit)."
        }
    }
}

/// Pure-Swift WAV decoder supporting 16-bit PCM, 24-bit PCM, 32-bit IEEE float, and WAVE_FORMAT_EXTENSIBLE.
/// Keeps channel 0 for multi-channel files. Matches OSSTagLab web/dsp.js decodeWav.
enum WavCodec {
    struct DecodedWav {
        let sampleRate: Int
        let samples: [Float]
    }

    static func decode(_ data: Data) throws -> DecodedWav {
        let bytes = [UInt8](data)
        let len = bytes.count
        guard len >= 12, fourCC(bytes, 0) == "RIFF", fourCC(bytes, 8) == "WAVE" else {
            throw WavError.invalidHeader
        }

        var fmt: (tag: UInt16, channels: UInt16, sampleRate: UInt32, bits: UInt16)?
        var dataOff = -1
        var dataLen = 0
        var off = 12

        while off + 8 <= len {
            let id = fourCC(bytes, off)
            let size = Int(readUInt32LE(bytes, off + 4))
            let body = off + 8
            if body + size > len {
                throw WavError.truncatedChunk(id)
            }
            if id == "fmt " {
                if size < 16 { throw WavError.invalidHeader }
                var tag = readUInt16LE(bytes, body)
                if tag == 0xFFFE {
                    if size < 40 { throw WavError.invalidHeader }
                    tag = readUInt16LE(bytes, body + 24)
                }
                fmt = (
                    tag: tag,
                    channels: readUInt16LE(bytes, body + 2),
                    sampleRate: readUInt32LE(bytes, body + 4),
                    bits: readUInt16LE(bytes, body + 14)
                )
            } else if id == "data" {
                dataOff = body
                dataLen = size
            }
            if fmt != nil && dataOff >= 0 { break }
            off = body + size + (size & 1)
        }

        guard let fmt else { throw WavError.missingChunk("fmt ") }
        guard dataOff >= 0 else { throw WavError.missingChunk("data") }
        guard fmt.channels >= 1, fmt.sampleRate >= 1 else { throw WavError.invalidHeader }

        let bytesPer = Int(fmt.bits) / 8
        let frameBytes = Int(fmt.channels) * bytesPer
        let frames = dataLen / frameBytes
        var samples = [Float](repeating: 0, count: frames)

        if fmt.tag == 1 && fmt.bits == 16 {
            for f in 0..<frames {
                let p = dataOff + f * frameBytes
                let raw = Int16(bitPattern: readUInt16LE(bytes, p))
                samples[f] = Float(raw) / 32768.0
            }
        } else if fmt.tag == 1 && fmt.bits == 24 {
            for f in 0..<frames {
                let p = dataOff + f * frameBytes
                var v = Int32(bytes[p]) | (Int32(bytes[p + 1]) << 8) | (Int32(bytes[p + 2]) << 16)
                if (v & 0x800000) != 0 { v -= 0x1000000 }
                samples[f] = Float(v) / 8388608.0
            }
        } else if fmt.tag == 3 && fmt.bits == 32 {
            for f in 0..<frames {
                let p = dataOff + f * frameBytes
                samples[f] = Float(bitPattern: readUInt32LE(bytes, p))
            }
        } else {
            throw WavError.unsupportedFormat(tag: fmt.tag, bits: fmt.bits)
        }

        return DecodedWav(sampleRate: Int(fmt.sampleRate), samples: samples)
    }

    static func decode(url: URL) throws -> DecodedWav {
        try decode(Data(contentsOf: url))
    }

    private static func fourCC(_ bytes: [UInt8], _ offset: Int) -> String {
        String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii) ?? ""
    }

    private static func readUInt16LE(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) |
            (UInt32(bytes[offset + 1]) << 8) |
            (UInt32(bytes[offset + 2]) << 16) |
            (UInt32(bytes[offset + 3]) << 24)
    }
}
