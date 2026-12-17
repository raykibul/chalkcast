import AppKit
import CameraKit
import PlatformKit
import SwiftUI

struct CameraSettingsPane: View {
    let services: AppServices

    private var camera: CameraCoordinator { services.camera }

    var body: some View {
        let settings = services.settings
        VStack(spacing: 0) {
            CameraPreview(services: services)
                .frame(height: 190)
                .padding([.top, .horizontal], 20)
            Form {
                Section {
                    CameraPicker(camera: camera, settings: settings)
                    if camera.offersPhoneOptions {
                        LabeledContent {
                            TurnPhoneButton(settings: settings)
                        } label: {
                            Text("iPhone")
                            Text("Unlock it and open its Camera app. Turn the picture until you are upright.")
                        }
                    }
                    Toggle(isOn: Bindable(settings).mirrorsCamera) {
                        Text("Mirror picture")
                        Text("Writing you hold up to the camera is then reversed for your students.")
                    }
                    Toggle(isOn: Bindable(settings).usesHighQualityCamera) {
                        Text("High quality")
                        Text("A sharper picture and finer edges around your hair. Uses more power.")
                    }
                }
                Section {
                    BackgroundModePicker(settings: settings).pickerStyle(.segmented)
                    switch settings.backgroundMode {
                    case .blur: BlurStrengthSlider(camera: camera, settings: settings)
                    case .replace: ReplacementPicker(camera: camera, settings: settings)
                    case .remove:
                        OutlinePicker(settings: settings).pickerStyle(.segmented)
                        if settings.outlineChoice != nil {
                            LabeledContent("Outline color") { OutlineColorPicker(settings: settings) }
                        }
                    case .none: EmptyView()
                    }
                }
                Section {
                    BubbleShapePicker(settings: settings).pickerStyle(.segmented)
                    LabeledContent {
                        BubbleSizePicker(settings: settings).pickerStyle(.segmented).labelsHidden()
                    } label: {
                        Text("Size")
                        Text(
                            settings.sizeChoice == nil
                                ? "Set by dragging the edge of the bubble." : "Or drag the edge of the bubble."
                        )
                    }
                }
            }
        }
    }
}

/// The live picture, in front of something like a slide so that a removed background can be told from a white one.
/// Uses the camera only while it can be seen.
struct CameraPreview: View {
    let services: AppServices
    /// As a camera recording shows it, instead of the bubble.
    var isFullFrame = false

    private var camera: CameraCoordinator { services.camera }

    var body: some View {
        ZStack {
            backdrop
            LivePicture(
                camera: camera,
                status: camera.status,
                shape: isFullFrame ? .roundedRect : services.settings.shapeChoice,
                isFullFrame: isFullFrame
            )
            .padding(isFullFrame ? 0 : 12)
            .accessibilityElement()
            .accessibilityLabel("Camera preview")
            overlay
        }
        .clipShape(.rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
    }

    private var backdrop: some View {
        Canvas { context, size in
            let side: CGFloat = 12
            for row in 0...Int(size.height / side) {
                for column in 0...Int(size.width / side) where (row + column).isMultiple(of: 2) {
                    let square = CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side)
                    context.fill(Path(square), with: .color(.primary.opacity(0.06)))
                }
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var overlay: some View {
        if camera.needsAccess {
            access
        } else {
            switch camera.status {
            case .off, .running: EmptyView()
            case .starting: ProgressView().controlSize(.small)
            case .disconnected, .noCamera: message(camera.statusDescription ?? "", icon: "video.slash")
            case .failed:
                VStack(spacing: 10) {
                    message(camera.statusDescription ?? "", icon: "exclamationmark.triangle")
                    Button("Try Again", action: camera.retry)
                }
            }
        }
    }

    private var access: some View {
        let isRefused = services.permissions.status(for: .camera) == .denied
        return VStack(spacing: 10) {
            message(
                isRefused
                    ? "Chalkcast is not allowed to use the camera."
                    : "Allow the camera to see a preview here.",
                icon: "video.slash"
            )
            if isRefused {
                Button("Open System Settings") { services.permissions.openSystemSettings(for: .camera) }
            } else {
                Button("Allow Camera…") { Task { await services.permissions.request(.camera) } }
            }
        }
        // macOS does not say when the switch in System Settings changes.
        .task {
            while !Task.isCancelled {
                services.permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func message(_ text: String, icon: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.title).foregroundStyle(.secondary)
            Text(text).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct LivePicture: NSViewRepresentable {
    let camera: CameraCoordinator
    let status: CameraCoordinator.Status
    let shape: BubbleShape
    let isFullFrame: Bool

    func makeNSView(context: Context) -> LivePictureView { LivePictureView(camera: camera, isFullFrame: isFullFrame) }
    func updateNSView(_ view: LivePictureView, context: Context) {
        view.shape = shape
        view.statusChanged(to: status)
    }
    static func dismantleNSView(_ view: LivePictureView, coordinator: ()) { view.stop() }
}

/// Follows the pipeline only while its window is really visible. SwiftUI's `onDisappear` is not enough: it is not
/// called when the settings window closes.
final class LivePictureView: NSView {
    private let camera: CameraCoordinator
    let picture = CameraBubbleView(frame: .zero)
    private var observers: [any NSObjectProtocol] = []
    private(set) var isRunning = false
    private let isFullFrame: Bool
    private var fullFrameUser: CameraCoordinator.FullFrameUser?

    var shape: BubbleShape = .circle {
        didSet {
            picture.shape = shape
            needsLayout = true
        }
    }

    init(camera: CameraCoordinator, isFullFrame: Bool = false) {
        self.camera = camera
        self.isFullFrame = isFullFrame
        super.init(frame: .zero)
        addSubview(picture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { stop() }

    override func layout() {
        super.layout()
        let ratio = BubbleGeometry(shape: shape).aspectRatio
        let height = min(bounds.height, bounds.width / ratio)
        let size = CGSize(width: height * ratio, height: height)
        picture.frame = CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        unobserve()
        if let window {
            observers = [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                    [weak self] note in
                    let isClosing = note.name == NSWindow.willCloseNotification
                    MainActor.assumeIsolated { self?.update(isClosing: isClosing) }
                }
            }
        }
        update()
    }

    override func viewDidHide() {
        super.viewDidHide()
        update()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        update()
    }

    private func update(isClosing: Bool = false) {
        let isVisible =
            !isClosing && window?.isVisible == true && window?.occlusionState.contains(.visible) == true
            && !isHiddenOrHasHiddenAncestor
        guard isVisible != isRunning else { return }
        isRunning = isVisible
        if isVisible {
            picture.connect(to: camera.pipeline)
            if isFullFrame { fullFrameUser = camera.beginFullFrame() } else { camera.addPreview(self) }
        } else {
            camera.removePreview(self)
            if let fullFrameUser { camera.endFullFrame(fullFrameUser) }
            fullFrameUser = nil
            picture.disconnect()
            picture.clear()
        }
    }

    /// Without a camera the last picture would stay, as a frozen face behind the message.
    func statusChanged(to status: CameraCoordinator.Status) {
        switch status {
        case .starting, .running: break
        case .off, .disconnected, .noCamera, .failed: picture.clear()
        }
    }

    func stop() {
        unobserve()
        update(isClosing: true)
    }

    private func unobserve() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }
}
