import Foundation

/// Serial connection to the scanner that delivers decoded messages on the main actor.
public final class ScannerLink: @unchecked Sendable {
    public let path: String
    private let port: SerialPort
    private var framer = ResponseFramer() // only touched on port.queue

    public var onMessages: (@MainActor ([ScannerMessage]) -> Void)?
    public var onDisconnect: (@MainActor (Error?) -> Void)?

    public init(path: String) {
        self.path = path
        port = SerialPort(path: path)
    }

    public func open() throws {
        port.onData = { [weak self] data in
            guard let self else { return }
            let messages = self.framer.feed(data)
            guard !messages.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.onMessages?(messages) }
            }
        }
        port.onClose = { [weak self] error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.onDisconnect?(error) }
            }
        }
        try port.open()
    }

    public func send(_ command: String) {
        port.write(command + "\r")
    }

    public func close() {
        port.close()
    }
}
