import Foundation

/// 16-bit PCM WAV for dictation (`POST /api/v1/agent/transcribe` takes WAV up to 8 MB).
public enum WAVEncoder {
    /// Recording rate for dictation: speech needs no more, and three minutes stay under 6 MB.
    public static let sampleRate = 16_000
    /// The longest dictation: three minutes.
    public static let maxDuration: TimeInterval = 180

    /// Encodes mono float samples in -1...1 (clipped) as a 16-bit little-endian WAV file.
    public static func encode(samples: [Float], sampleRate: Int = sampleRate) -> Data {
        let dataSize = samples.count * 2
        var data = Data(capacity: 44 + dataSize)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))  // chunk size
        append(UInt16(1))  // PCM
        append(UInt16(1))  // mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))  // byte rate
        append(UInt16(2))  // block align
        append(UInt16(16))  // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(dataSize))
        for sample in samples {
            let clipped = max(-1, min(1, sample.isFinite ? sample : 0))
            append(Int16(clipped * Float(Int16.max)))
        }
        return data
    }
}
