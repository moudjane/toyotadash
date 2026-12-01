import Foundation

/// A byte pipe to an ELM327 dongle, whatever the radio underneath (BLE, or a fake in tests).
/// `ELMDriver` only talks to this.
protocol ELMTransport: AnyObject, Sendable {
    /// Sends raw bytes to the dongle. Throws when the link is lost.
    func write(_ data: Data) async throws
    /// The next bytes received, waiting up to `timeout`. Nil on timeout; throws when the link is lost.
    func read(timeout: Duration) async throws -> Data?
    /// Drops bytes already received but not read yet (leftovers of a timed-out answer).
    func clearInput()
    func close()
}

struct ELMError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Received chunks, waiting to be read. Thread-safe: Bluetooth pushes from its queue, the
/// driver reads from its actor. One reader at a time.
final class ByteInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [Data] = []
    private var waiter: (id: UInt64, continuation: CheckedContinuation<Data?, Never>)?
    private var nextID: UInt64 = 0
    private var closed = false

    var isClosed: Bool { lock.withLock { closed } }

    func push(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        if let w = waiter {
            waiter = nil
            lock.unlock()
            w.continuation.resume(returning: data)
        } else {
            chunks.append(data)
            lock.unlock()
        }
    }

    func clear() { lock.withLock { chunks.removeAll() } }

    func close() {
        lock.lock()
        closed = true
        let w = waiter
        waiter = nil
        lock.unlock()
        w?.continuation.resume(returning: nil)
    }

    /// Next chunk, or nil after `timeout` (or once closed).
    func next(timeout: Duration) async -> Data? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            lock.lock()
            if !chunks.isEmpty {
                let d = chunks.removeFirst()
                lock.unlock()
                continuation.resume(returning: d)
                return
            }
            if closed {
                lock.unlock()
                continuation.resume(returning: nil)
                return
            }
            nextID += 1
            let id = nextID
            waiter = (id, continuation)
            lock.unlock()

            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.expire(id)
            }
        }
    }

    private func expire(_ id: UInt64) {
        lock.lock()
        guard let w = waiter, w.id == id else { lock.unlock(); return }
        waiter = nil
        lock.unlock()
        w.continuation.resume(returning: nil)
    }
}
