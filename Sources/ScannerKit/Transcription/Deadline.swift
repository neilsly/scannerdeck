import Foundation

/// Thrown by `Deadline.run` when the operation takes too long.
public struct DeadlineExceeded: Error, Equatable, LocalizedError {
    public var seconds: Double
    public init(seconds: Double) { self.seconds = seconds }
    public var errorDescription: String? { "Timed out after \(Int(seconds.rounded())) s" }
}

/// Runs async work with a time limit that holds even when the work ignores cancellation.
///
/// A task group can't do this: leaving the group waits for every child, so a child stuck in
/// a framework call that never returns (seen with `SpeechAnalyzer`) blocks the caller
/// forever. Here the caller resumes at the deadline; the stuck work is cancelled and left to
/// finish (or not) on its own.
public enum Deadline {
    public static func run<T: Sendable>(seconds: Double,
                                        operation: @escaping @Sendable () async throws -> T) async throws -> T
    {
        let once = ResumeOnce<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                once.set(continuation)
                let work = Task {
                    do { once.resume(.success(try await operation())) } catch { once.resume(.failure(error)) }
                }
                let timer = Task {
                    try? await Task.sleep(for: .seconds(seconds))
                    if once.resume(.failure(DeadlineExceeded(seconds: seconds))) { work.cancel() }
                }
                once.onResume { timer.cancel() }
            }
        } onCancel: {
            once.resume(.failure(CancellationError()))
        }
    }
}

/// Resumes a continuation exactly once, whichever side gets there first.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var pending: Result<T, Error>?
    private var done = false
    private var cleanup: (() -> Void)?

    func set(_ c: CheckedContinuation<T, Error>) {
        lock.lock()
        if let pending {
            lock.unlock()
            c.resume(with: pending)
            return
        }
        continuation = c
        lock.unlock()
    }

    func onResume(_ f: @escaping () -> Void) {
        lock.lock()
        if done { lock.unlock(); f(); return }
        cleanup = f
        lock.unlock()
    }

    /// True when this call was the one that resumed.
    @discardableResult
    func resume(_ result: Result<T, Error>) -> Bool {
        lock.lock()
        guard !done else { lock.unlock(); return false }
        done = true
        let c = continuation, f = cleanup
        continuation = nil; cleanup = nil
        if c == nil { pending = result }
        lock.unlock()
        c?.resume(with: result)
        f?()
        return true
    }
}
