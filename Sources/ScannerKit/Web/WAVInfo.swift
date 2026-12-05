import Foundation

/// Format and length of a RIFF/WAVE file, read from its header by walking the chunks (SDS100
/// clips have a `LIST` chunk before `fmt `, so the header isn't a fixed 44 bytes).
public struct WAVInfo: Equatable, Sendable {
    public var formatTag: UInt16
    public var channels: Int
    public var sampleRate: Int
    public var bitsPerSample: Int
    public var dataBytes: Int

    public init(formatTag: UInt16, channels: Int, sampleRate: Int, bitsPerSample: Int, dataBytes: Int) {
        self.formatTag = formatTag
        self.channels = channels
        self.sampleRate = sampleRate
        self.bitsPerSample = bitsPerSample
        self.dataBytes = dataBytes
    }

    public var duration: TimeInterval {
        let bytesPerSecond = sampleRate * channels * max(1, bitsPerSample / 8)
        return bytesPerSecond > 0 ? TimeInterval(dataBytes) / TimeInterval(bytesPerSecond) : 0
    }

    /// Linear PCM (plain or WAVE_FORMAT_EXTENSIBLE), which every browser's `<audio>` plays.
    public var isBrowserPlayablePCM: Bool { formatTag == 1 || formatTag == 0xFFFE }

    /// Reads the first 64 KB of the file.
    public static func read(_ url: URL) -> WAVInfo? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 65536) else { return nil }
        return parse(data)
    }

    public static func parse(_ data: Data) -> WAVInfo? {
        let bytes = [UInt8](data)
        func u32(_ i: Int) -> Int? {
            guard i >= 0, i + 4 <= bytes.count else { return nil }
            return Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24
        }
        func u16(_ i: Int) -> Int? {
            guard i >= 0, i + 2 <= bytes.count else { return nil }
            return Int(bytes[i]) | Int(bytes[i + 1]) << 8
        }
        func tag(_ i: Int) -> String? {
            guard i >= 0, i + 4 <= bytes.count else { return nil }
            return String(bytes: bytes[i ..< i + 4], encoding: .ascii)
        }
        guard tag(0) == "RIFF", tag(8) == "WAVE" else { return nil }
        var offset = 12
        var format: (tag: Int, channels: Int, rate: Int, bits: Int)?
        var dataBytes: Int?
        while format == nil || dataBytes == nil {
            guard let id = tag(offset), let size = u32(offset + 4) else { break }
            let body = offset + 8
            switch id {
            case "fmt ":
                guard size >= 16, let t = u16(body), let ch = u16(body + 2), let rate = u32(body + 4),
                      let bits = u16(body + 14) else { return nil }
                format = (t, ch, rate, bits)
            case "data":
                dataBytes = size
            default:
                break
            }
            offset = body + size + (size & 1) // chunks are padded to an even size
        }
        guard let format, let dataBytes, format.channels > 0, format.rate > 0 else { return nil }
        return WAVInfo(formatTag: UInt16(truncatingIfNeeded: format.tag), channels: format.channels,
                       sampleRate: format.rate, bitsPerSample: format.bits, dataBytes: dataBytes)
    }
}
