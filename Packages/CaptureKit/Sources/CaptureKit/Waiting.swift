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
            settledRequests = request
            change = nil
            return failure
        }
        self.change = change
        return change
    }
}
