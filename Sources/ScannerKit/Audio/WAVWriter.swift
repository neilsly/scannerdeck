import Foundation

/// Streaming 16-bit PCM WAV writer (canonical 44-byte header, mono by default).
///
/// The header is written up front with zero sizes and patched by `finish()`, so a file that
/// is still being written (or was cut short by a crash) is valid apart from its lengths.
/// Writes either to a file / `FileHandle` or to memory (`WAVWriter(sampleRate:)`, read back
/// with `data`). Not thread-safe; use from one thread or serial queue.
public final class WAVWriter {
    public enum WriterError: Error { case finished, tooLarge }

    private enum Sink {
        case file(FileHandle, start: UInt64, ownsHandle: Bool)
        case memory
    }

    public let sampleRate: Int
    public let channels: Int
    public let url: URL?
    /// Frames (samples per channel) written so far.
    public private(set) var frameCount = 0
    public private(set) var isFinished = false
    private var sink: Sink
    private var memory = Data()

    public var dataBytes: Int { frameCount * channels * 2 }
    public var duration: TimeInterval { Double(frameCount) / Double(sampleRate) }

    /// In memory; read the result from `data`.
    public init(sampleRate: Int, channels: Int = 1) {
        self.sampleRate = sampleRate
        self.channels = channels
        url = nil
        sink = .memory
        memory = Self.header(sampleRate: sampleRate, channels: channels, dataBytes: 0)
    }

    /// Creates (or truncates) the file at `url`, creating its folder if needed.
    public convenience init(url: URL, sampleRate: Int, channels: Int = 1) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = try FileHandle(forWritingTo: url)
        try self.init(fileHandle: handle, sampleRate: sampleRate, channels: channels, url: url, ownsHandle: true)
    }

    /// Writes at the handle's current offset. The handle is not closed by `finish()`.
    public convenience init(fileHandle: FileHandle, sampleRate: Int, channels: Int = 1) throws {
        try self.init(fileHandle: fileHandle, sampleRate: sampleRate, channels: channels, url: nil, ownsHandle: false)
    }

    private init(fileHandle: FileHandle, sampleRate: Int, channels: Int, url: URL?, ownsHandle: Bool) throws {
        self.sampleRate = sampleRate
        self.channels = channels
        self.url = url
        let start = try fileHandle.offset()
        sink = .file(fileHandle, start: start, ownsHandle: ownsHandle)
        try fileHandle.write(contentsOf: Self.header(sampleRate: sampleRate, channels: channels, dataBytes: 0))
    }

    deinit {
        if case let .file(handle, _, true) = sink, !isFinished { try? handle.close() }
    }

    /// The whole WAV file for an in-memory writer (header current as of the last write); nil for files.
    public var data: Data? {
        guard case .memory = sink else { return nil }
        return memory
    }

    /// Float samples (interleaved if `channels > 1`), clamped to 16 bits.
    public func write(_ samples: [Float]) throws {
        try writeBytes(AudioPCM.pcm16LE(samples), samples: samples.count)
    }

    public func write(_ samples: ArraySlice<Float>) throws {
        try writeBytes(AudioPCM.pcm16LE(samples), samples: samples.count)
    }

    public func write(int16 samples: [Int16]) throws {
        var data = Data(capacity: samples.count * 2)
        for s in samples {
            let v = UInt16(bitPattern: s)
            data.append(UInt8(v & 0xFF))
            data.append(UInt8(v >> 8))
        }
        try writeBytes(data, samples: samples.count)
    }

    private func writeBytes(_ bytes: Data, samples: Int) throws {
        guard !isFinished else { throw WriterError.finished }
        guard 36 + dataBytes + bytes.count <= Int(UInt32.max) else { throw WriterError.tooLarge }
        switch sink {
        case let .file(handle, _, _): try handle.write(contentsOf: bytes)
        case .memory:
            memory.append(bytes)
            Self.patch(&memory, dataBytes: dataBytes + bytes.count)
        }
        frameCount += samples / max(1, channels)
    }

    /// Patches the header sizes and, for a writer that opened its own file, closes it.
    /// Safe to call more than once.
    public func finish() throws {
        guard !isFinished else { return }
        isFinished = true
        guard case let .file(handle, start, owns) = sink else { return }
        defer { if owns { try? handle.close() } }
        let end = try handle.offset()
        try handle.seek(toOffset: start + 4)
        try handle.write(contentsOf: Self.le32(36 + dataBytes))
        try handle.seek(toOffset: start + 40)
        try handle.write(contentsOf: Self.le32(dataBytes))
        try handle.seek(toOffset: end)
        if owns { try handle.synchronize() }
    }

    // MARK: Header

    public static func header(sampleRate: Int, channels: Int, dataBytes: Int) -> Data {
        var d = Data()
        d.append(contentsOf: Array("RIFF".utf8)); d.append(le32(36 + dataBytes))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); d.append(le32(16))
        d.append(le16(1)) // PCM
        d.append(le16(channels))
        d.append(le32(sampleRate))
        d.append(le32(sampleRate * channels * 2)) // byte rate
        d.append(le16(channels * 2)) // block align
        d.append(le16(16))
        d.append(contentsOf: Array("data".utf8)); d.append(le32(dataBytes))
        return d
    }

    private static func patch(_ d: inout Data, dataBytes: Int) {
        d.replaceSubrange(d.startIndex + 4 ..< d.startIndex + 8, with: le32(36 + dataBytes))
        d.replaceSubrange(d.startIndex + 40 ..< d.startIndex + 44, with: le32(dataBytes))
    }

    private static func le32(_ v: Int) -> Data {
        let u = UInt32(truncatingIfNeeded: v)
        return Data([UInt8(u & 0xFF), UInt8(u >> 8 & 0xFF), UInt8(u >> 16 & 0xFF), UInt8(u >> 24)])
    }

    private static func le16(_ v: Int) -> Data {
        let u = UInt16(truncatingIfNeeded: v)
        return Data([UInt8(u & 0xFF), UInt8(u >> 8)])
    }
}
