import Observation

/// Runs `body` now, and again after every change of anything observable that it read, until `owner` is gone.
///
/// Changes are seen one main-actor turn later, several at once as one. What `body` itself changes does not run it again.
/// With `then`, only `body` is watched, and `then` runs after it.
@MainActor
func observeChanges<Owner: AnyObject & Sendable>(
    of owner: Owner,
    _ body: @escaping @MainActor (Owner) -> Void,
    then action: @escaping @MainActor (Owner) -> Void = { _ in }
) {
    withObservationTracking {
        body(owner)
    } onChange: { [weak owner] in
        Task { @MainActor in
            if let owner { observeChanges(of: owner, body, then: action) }
        }
    }
    action(owner)
}
