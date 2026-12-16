import Dispatch
import Foundation

/// A real camera. Survives unplugging: when the same camera comes back, frames continue by themselves.
///
/// Needs camera permission, but never asks for it: `start` throws `CameraSourceError.notAuthorized` instead.
public final class CaptureSessionFrameSource: CameraFrameSource {
    private struct Client {
        let queue: DispatchQueue
        let onFrame: @Sendable (CameraFrame) -> Void
        let onEvent: @Sendable (CameraSourceEvent) -> Void
    }

    /// What only `queue` may touch.
    // @unchecked: all variables are used exclusively on `queue`.
    private final class Session: @unchecked Sendable {
        var client: Client?
        /// The camera in use, or the one being waited for.
        var cameraID: String?
        var isOpen = false
        var lastRecovery: ContinuousClock.Instant?
    }

    /// A camera that fails again this soon after a restart is given up on.
    private static let recoveryInterval = Duration.seconds(5)

    private let requestedID: String?
    private let camera: any CameraHardware
    private let queue = DispatchQueue(label: "com.raykibul.chalkcast.camera.session", qos: .userInitiated)
    private let session = Session()

    /// - Parameter deviceID: A `CameraDevice.id`, or nil for the system's default camera.
    public convenience init(deviceID: String?) {
        self.init(deviceID: deviceID, camera: CaptureSessionCamera())
    }

    init(deviceID: String?, camera: any CameraHardware) {
        requestedID = deviceID
        self.camera = camera
    }

    public func start(
        on queue: DispatchQueue,
        onFrame: @escaping @Sendable (CameraFrame) -> Void,
        onEvent: @escaping @Sendable (CameraSourceEvent) -> Void
    ) throws {
        try self.queue.sync {
            guard session.client == nil else { return }
            guard camera.isAuthorized else { throw CameraSourceError.notAuthorized }
            session.client = Client(queue: queue, onFrame: onFrame, onEvent: onEvent)
            session.cameraID = requestedID
            session.lastRecovery = nil
            // Watch first, so a camera pulled out while it opens is not missed.
            camera.watch { [weak self] change in
                guard let self else { return }
                self.queue.async { self.handle(change) }
            }
            do {
                try open()
            } catch {
                close()
                throw error
            }
        }
    }

    public func stop() {
        queue.sync { close() }
    }

    private func close() {
        camera.unwatch()
        camera.close()
        session.client = nil
        session.isOpen = false
    }

    private func open() throws {
        guard let client = session.client else { return }
        session.cameraID = try camera.open(
            deviceID: session.cameraID,
            queue: client.queue,
            onFrame: client.onFrame,
            onPortrait: { client.onEvent(.systemPortraitChanged(isActive: $0)) }
        )
        session.isOpen = true
    }

    private func handle(_ change: CameraHardwareChange) {
        guard let client = session.client else { return }
        switch change {
        case .disconnected(let id):
            guard id == session.cameraID else { return }
            camera.close()
            session.isOpen = false
            client.onEvent(.disconnected)
        case .connected(let id):
            guard !session.isOpen, id == session.cameraID else { return }
            do {
                try open()
                client.onEvent(.reconnected)
            } catch {
                client.onEvent(.failed)
            }
        case .stoppedWithError:
            guard session.isOpen else { return }
            camera.close()
            session.isOpen = false
            let now = ContinuousClock.now
            if let last = session.lastRecovery, now - last < Self.recoveryInterval {
                client.onEvent(.failed)
                return
            }
            session.lastRecovery = now
            do {
                try open()
            } catch {
                client.onEvent(.failed)
            }
        }
    }
}
