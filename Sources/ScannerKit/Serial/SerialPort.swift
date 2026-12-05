import Darwin
import Foundation

public enum SerialPortError: LocalizedError {
    case openFailed(path: String, code: Int32)
    case configurationFailed(code: Int32)
    case readFailed(code: Int32)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(path, code):
            return "Could not open \(path): \(String(cString: strerror(code)))"
        case let .configurationFailed(code):
            return "Could not configure serial port: \(String(cString: strerror(code)))"
        case let .readFailed(code):
            return "Serial read failed: \(String(cString: strerror(code)))"
        }
    }
}

/// Minimal POSIX serial port. The SDS100 enumerates as a USB CDC-ACM device
/// (`/dev/cu.usbmodem*`) so no driver is required on macOS.
/// All I/O happens on `queue`; callbacks are invoked on that queue.
public final class SerialPort: @unchecked Sendable {
    public let path: String
    public let queue: DispatchQueue

    public var onData: ((Data) -> Void)?
    public var onClose: ((Error?) -> Void)?

    private var fd: Int32 = -1
    private var source: DispatchSourceRead?

    public init(path: String, queue: DispatchQueue = DispatchQueue(label: "ScannerKit.serial")) {
        self.path = path
        self.queue = queue
    }

    deinit { source?.cancel() }

    /// Serial devices that look like USB scanners.
    public static func availablePorts() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return items
            .filter { $0.hasPrefix("cu.usbmodem") || $0.hasPrefix("cu.usbserial") || $0.hasPrefix("cu.SLAB") }
            .map { "/dev/" + $0 }
            .sorted()
    }

    public func open(baudRate: Int = 115_200) throws {
        let f = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard f >= 0 else { throw SerialPortError.openFailed(path: path, code: errno) }

        var t = termios()
        guard tcgetattr(f, &t) == 0 else {
            let code = errno
            Darwin.close(f)
            throw SerialPortError.configurationFailed(code: code)
        }
        cfmakeraw(&t)
        cfsetspeed(&t, speed_t(baudRate))
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        t.c_cflag &= ~tcflag_t(CCTS_OFLOW | CRTS_IFLOW)
        guard tcsetattr(f, TCSANOW, &t) == 0 else {
            let code = errno
            Darwin.close(f)
            throw SerialPortError.configurationFailed(code: code)
        }
        tcflush(f, TCIOFLUSH)

        queue.sync {
            self.fd = f
            let src = DispatchSource.makeReadSource(fileDescriptor: f, queue: queue)
            src.setEventHandler { [weak self] in self?.readAvailable() }
            src.setCancelHandler { Darwin.close(f) }
            self.source = src
            src.resume()
        }
    }

    public func close() {
        queue.async { self.shutdown(error: nil, notify: false) }
    }

    public func write(_ string: String) {
        write(Data(string.utf8))
    }

    public func write(_ data: Data) {
        queue.async {
            guard self.fd >= 0 else { return }
            let fd = self.fd
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                var retries = 0
                while offset < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                    if n > 0 {
                        offset += n
                    } else if n < 0, errno == EAGAIN || errno == EINTR, retries < 200 {
                        retries += 1
                        usleep(2_000)
                    } else {
                        break
                    }
                }
            }
        }
    }

    private func readAvailable() {
        guard fd >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                onData?(Data(buffer[0 ..< n]))
                if n < buffer.count { return }
            } else if n == 0 {
                shutdown(error: nil, notify: true) // device went away
                return
            } else {
                let code = errno
                if code == EAGAIN || code == EINTR { return }
                shutdown(error: SerialPortError.readFailed(code: code), notify: true)
                return
            }
        }
    }

    private func shutdown(error: Error?, notify: Bool) {
        guard fd >= 0 else { return }
        fd = -1
        source?.cancel() // closes the descriptor
        source = nil
        if notify { onClose?(error) }
    }
}
