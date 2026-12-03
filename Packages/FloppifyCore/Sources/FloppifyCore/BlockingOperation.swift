import Foundation

/// Cancellation state readable from a dispatch queue, where `Task.isCancelled` is not.
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
    }
}

/// Runs blocking device I/O on a dedicated queue, off the cooperative thread pool.
/// Cancelling the calling task sets the flag; `body` decides where to stop.
func runBlockingOperation<Success: Sendable, Failure: Error>(
    _ body: @escaping @Sendable (CancellationFlag) throws(Failure) -> Success
) async throws(Failure) -> Success {
    let flag = CancellationFlag()
    let queue = DispatchQueue(label: "FloppifyCore.operation", qos: .userInitiated)
    let result: Result<Success, Failure> = await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            queue.async {
                do throws(Failure) {
                    continuation.resume(returning: .success(try body(flag)))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
    } onCancel: {
        flag.cancel()
    }
    return try result.get()
}
