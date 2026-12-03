import Foundation
@testable import FloppifyCore

/// Runs an operation and returns its outcome with every event it sent.
func collecting<T: Sendable>(
    _ operation: (ProgressSink) async throws -> T
) async -> (result: Result<T, any Error>, events: [OperationEvent]) {
    let (stream, sink) = AsyncStream.makeStream(of: OperationEvent.self)
    let result: Result<T, any Error>
    do {
        result = .success(try await operation(sink))
    } catch {
        result = .failure(error)
    }
    // Ends only if the operation finished the stream.
    var events: [OperationEvent] = []
    for await event in stream { events.append(event) }
    return (result, events)
}

extension [OperationEvent] {
    func sectors(_ phase: OperationPhase) -> [SectorResult] {
        flatMap { event -> [SectorResult] in
            if case .trackFinished(phase, _, let sectors, _, _) = event { sectors } else { [] }
        }
    }

    func completedBytes(_ phase: OperationPhase) -> [Int] {
        compactMap { event in
            if case .trackFinished(phase, _, _, let completed, _) = event { completed } else { nil }
        }
    }

    func status(_ phase: OperationPhase, lba: Int) -> SectorStatus? {
        sectors(phase).first { $0.lba == lba }?.status
    }
}

/// Starts `operation` in a task that `device` cancels on the first call matching `trigger`.
func cancelling<T: Sendable>(
    _ device: FakeBlockDevice,
    when trigger: @escaping @Sendable (FakeBlockDevice.Call) -> Bool,
    operation: @escaping @Sendable () async throws -> T
) async -> Result<T, any Error> {
    let box = TaskBox<T>()
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let task = Task {
        for await _ in gate {}
        return try await operation()
    }
    box.task = task
    device.onCall = { call in
        if trigger(call) { box.task?.cancel() }
    }
    open.finish()
    return await task.result.mapError { $0 as any Error }
}

private final class TaskBox<T: Sendable>: @unchecked Sendable {
    var task: Task<T, any Error>?
}
