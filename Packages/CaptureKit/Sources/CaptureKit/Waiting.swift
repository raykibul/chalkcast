/// What `task` came to, or nil when it is not done by `deadline`. It then goes on; nothing here cancels it.
func outcome<Success: Sendable, Failure: Error>(
    of task: Task<Success, Failure>,
    by deadline: ContinuousClock.Instant
) async -> Result<Success, Failure>? {
    guard deadline > .now else { return nil }
    let (results, sink) = AsyncStream<Result<Success, Failure>>.makeStream()
    Task {
        sink.yield(await task.result)
        sink.finish()
    }
    let timer = Task {
        try? await Task.sleep(until: deadline)
        sink.finish()
    }
    defer { timer.cancel() }
    for await result in results { return result }
    return nil
}

/// Keeps something that takes time to change at the value asked for last.
actor LatestSetting<Value: Sendable> {
    private var wanted: Value?
    private var requests = 0
    private var settledRequests = 0
    private var change: Task<(any Error)?, Never>?
    private var apply: (@Sendable (Value) async throws -> Void)?
    /// Since when nothing could be applied.
    private var failingSince: ContinuousClock.Instant?

    /// Returns when this value, or one asked for later, is in effect. Before `start` it is only remembered.
    func set(_ value: Value) async throws {
        wanted = value
        requests += 1
        try await settle()
    }

    /// From now on values are applied, beginning with the one remembered.
    func start(_ apply: @escaping @Sendable (Value) async throws -> Void) async throws {
        self.apply = apply
        try await settle()
    }

    func stop() { apply = nil }

    /// Applies the latest value again as long as that fails, until the task is cancelled. `report` is called with false
    /// when it has failed for `patience`, and with true when it works again.
    func keepTrying(
        every interval: Duration,
        patience: Duration,
        report: @Sendable (Bool) -> Void
    ) async {
        var works = true
        while true {
            try? await Task.sleep(for: interval)
            if failingSince != nil {
                requests += 1
                try? await settle()
            }
            guard !Task.isCancelled else { return }
            let worksNow = failingSince.map { works && .now - $0 < patience } ?? true
            if worksNow != works { report(worksNow) }
            works = worksNow
        }
    }

    private func settle() async throws {
        let request = requests
        while settledRequests < request, let apply, let wanted {
            let change = self.change ?? begin(wanted, apply)
            if let error = await change.value, settledRequests >= request { throw error }
        }
    }

    /// One change at a time; whatever is asked for meanwhile comes next.
    private func begin(
        _ value: Value,
        _ apply: @escaping @Sendable (Value) async throws -> Void
    ) -> Task<(any Error)?, Never> {
        let request = requests
        let change = Task { () -> (any Error)? in
            var failure: (any Error)?
            do { try await apply(value) } catch { failure = error }
            failingSince = failure == nil ? nil : failingSince ?? .now
            settledRequests = request
            change = nil
            return failure
        }
        self.change = change
        return change
    }
}

/// Settings that take time to change and are changed from several places. One change at a time, and one that fails is
/// forgotten, so that no later one brings it along.
actor SharedSettings<Value: Sendable & Equatable> {
    private(set) var current: Value
    private let apply: @Sendable (Value) async throws -> Void
    private var last: Task<Void, any Error>?

    init(_ value: Value, apply: @escaping @Sendable (Value) async throws -> Void) {
        current = value
        self.apply = apply
    }

    func change(_ edit: @escaping @Sendable (inout Value) -> Void) async throws {
        let previous = last
        let change = Task {
            _ = await previous?.result
            var new = current
            edit(&new)
            guard new != current else { return }
            try await apply(new)
            current = new
        }
        last = change
        try await change.value
    }
}
