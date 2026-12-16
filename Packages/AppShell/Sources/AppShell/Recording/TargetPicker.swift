import AppKit
import CaptureKit
import Observation
import PlatformKit
import SwiftUI

/// Lets the teacher choose a display, a window, an area or the camera. A click chooses at once, so closing the window
/// keeps the choice for ⌥⌘R.
@MainActor
@Observable
final class TargetPickerWindow {
    enum Tab: String, CaseIterable, Identifiable {
        case screen = "Screen"
        case window = "Window"
        case region = "Area"
        case camera = "Camera"
        var id: Self { self }
    }

    enum Windows: Equatable {
        case loading
        case loaded([RecordableWindow])
        case notPermitted
        case failed
    }

    var tab = Tab.screen {
        didSet {
            guard tab != oldValue else { return }
            reason = nil
            reload()
        }
    }
    /// Why the teacher has to choose again. Gone as soon as they do something about it.
    private(set) var reason: String?
    private(set) var windows = Windows.loading
    private(set) var thumbnails: [String: CGImage] = [:]
    private(set) var icons: [String: NSImage] = [:]

    @ObservationIgnored private(set) var panel: RecordingPanel?
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// Both can be gone while pictures are still being made.
    @ObservationIgnored private weak var services: AppServices?
    @ObservationIgnored private weak var recording: RecordingCoordinator?
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let recordedWindows: RecordedWindows
    let targets: RecordingTargets
    /// The level of the chosen microphone. Runs only while the teacher can see it.
    let meter = LevelMeterModel()
    private(set) var isListening = false
    @ObservationIgnored private var listening: Task<Void, Never>?
    /// The picker is open, and not put away for selecting an area.
    @ObservationIgnored private var isPresented = false
    /// Another window covers the picker, it is on another desktop, or Chalkcast is hidden.
    @ObservationIgnored private var isOutOfSight = false
    @ObservationIgnored private var sightObserver: (any NSObjectProtocol)?

    init(services: AppServices?, recording: RecordingCoordinator) {
        self.services = services
        self.recording = recording
        settings = recording.settings
        recordedWindows = recording.recordedWindows
        targets = recording.targets
        observeChanges(of: self) {
            _ = $0.settings.microphoneChoice
            _ = $0.services?.permissions.status(for: .microphone)
        } then: {
            $0.listen()
        }
    }

    // MARK: Microphone level

    /// Starts or stops listening, whatever the moment asks for. Never asks for permission.
    private func listen() {
        listening?.cancel()
        listening = nil
        meter.reset()
        isListening =
            isPresented && !isOutOfSight && settings.recordsMicrophone
            && services?.permissions.status(for: .microphone) == .granted
        guard isListening, let levels = recording?.environment.microphoneLevels(settings.microphoneID) else { return }
        listening = Task { [weak self] in
            for await level in levels {
                guard !Task.isCancelled else { return }
                self?.meter.update(level)
            }
        }
    }

    private func watchSight(of panel: NSPanel) {
        sightObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel else { return }
                let isOutOfSight = !panel.occlusionState.contains(.visible)
                guard isOutOfSight != self.isOutOfSight else { return }
                self.isOutOfSight = isOutOfSight
                self.listen()
            }
        }
    }

    // MARK: Window

    var region: SavedRegion? { settings.lastRegion }

    /// `reason` tells why the teacher has to choose again.
    func show(reason: String? = nil) {
        guard let services, let recording, recording.phase == .notRecording else { return }
        targets.refreshDisplays()
        tab =
            switch targets.choice {
            case .window: .window
            case .region: .region
            case .camera: .camera
            case .display, nil: .screen
            }
        self.reason = reason
        if panel == nil {
            let panel = RecordingPanel(.titled, title: "Choose What to Record", level: .floating)
            panel.setContent(TargetPickerView(picker: self, services: services, recording: recording))
            panel.onCancel = { [weak self] in self?.close() }
            panel.center()
            self.panel = panel
            isOutOfSight = false
            watchSight(of: panel)
        }
        services.annotation.uncoverWindows()
        present()
        reload()
    }

    private func present() {
        guard let panel, let recording else { return }
        recording.environment.orderFront(panel)
        if panel.isVisible { panel.makeKey() }
        isPresented = true
        listen()
    }

    func close() {
        loading?.cancel()
        loading = nil
        isPresented = false
        listen()
        guard let panel else { return }
        self.panel = nil
        if let sightObserver { NotificationCenter.default.removeObserver(sightObserver) }
        sightObserver = nil
        thumbnails = [:]
        panel.close()
    }

    func reload() {
        loading?.cancel()
        loading = Task { await load() }
    }

    /// Waits for the pictures, for the self-test.
    func loaded() async { await loading?.value }

    private func load() async {
        let visible = Array(recordedWindows.windowIDs)
        switch tab {
        case .screen, .region:
            for display in targets.displays {
                let image = await targets.catalog.thumbnail(of: .display(display.id), showing: visible)
                guard !Task.isCancelled else { return }
                thumbnails[display.uuid] = image
            }
        case .window:
            do {
                let list = try await targets.catalog.windows()
                guard !Task.isCancelled else { return }
                windows = .loaded(list)
                for window in list where icons[window.bundleIdentifier] == nil {
                    let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: window.bundleIdentifier)
                    icons[window.bundleIdentifier] = app.map { NSWorkspace.shared.icon(forFile: $0.path) }
                }
                for window in list {
                    let image = await targets.catalog.thumbnail(of: .window(window.id), showing: [])
                    guard !Task.isCancelled else { return }
                    thumbnails["\(window.id)"] = image
                }
            } catch RecordingError.screenRecordingNotPermitted {
                windows = .notPermitted
            } catch {
                windows = .failed
            }
        case .camera: break
        }
    }

    /// Whether the visible tab has what would be recorded, so that "Start Recording" never surprises.
    var canStart: Bool {
        switch (tab, targets.choice) {
        case (.screen, .display(let uuid)): targets.displays.contains { $0.uuid == uuid }
        case (.screen, nil): targets.displays.count == 1
        case (.window, .window):
            if case .loaded(let list) = windows { list.contains { $0.id == targets.window?.id } } else { false }
        case (.region, .region):
            region.map { region in targets.displays.contains { $0.uuid == region.displayUUID } } ?? false
        // There is only one thing to choose here, so it needs no click first.
        case (.camera, _): services?.camera.canRecord ?? false
        default: false
        }
    }

    func chooseCamera() {
        targets.chooseCamera()
        reason = nil
    }

    func choose(_ display: RecordableDisplay) {
        targets.choose(display)
        reason = nil
    }

    func choose(_ window: RecordableWindow) {
        targets.choose(window)
        reason = nil
    }

    func choose(_ region: SavedRegion) {
        targets.choose(region)
        reason = nil
    }

    func selectRegion() {
        guard let recording else { return }
        panel?.orderOut(nil)
        isPresented = false
        listen()
        recording.regionSelector.open(on: targets.displays, startingWith: region) { [weak self] chosen in
            guard let self else { return }
            if let chosen { choose(chosen) }
            present()
        }
    }

    func start() {
        // Looking at the tab does not choose the camera.
        if tab == .camera { chooseCamera() }
        close()
        recording?.startRecording()
    }
}

struct TargetPickerView: View {
    @Bindable var picker: TargetPickerWindow
    let services: AppServices
    let recording: RecordingCoordinator

    private let columns = [GridItem(.adaptive(minimum: 180, maximum: 240), spacing: 14)]

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                Text("Choose what to record").font(.title2.bold())
                Picker("Kind", selection: $picker.tab) {
                    ForEach(TargetPickerWindow.Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 340)
                if let reason = picker.reason {
                    Label(reason, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 22)
            .padding(.bottom, 14)
            content.frame(height: 290)
            Divider()
            footer.padding(16)
        }
        .frame(width: 660)
    }

    @ViewBuilder private var content: some View {
        switch picker.tab {
        case .screen: screens
        case .window: windows
        case .region: region
        case .camera: CameraTargetView(picker: picker, services: services)
        }
    }

    private var screens: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(picker.targets.displays) { display in
                    TargetCard(
                        title: display.name,
                        detail: "\(Int(display.frame.width)) × \(Int(display.frame.height))",
                        image: picker.thumbnails[display.uuid],
                        icon: nil,
                        placeholder: "display",
                        isSelected: isSelected(display)
                    ) {
                        picker.choose(display)
                    }
                }
            }
            .padding(20)
        }
    }

    private func isSelected(_ display: RecordableDisplay) -> Bool {
        switch picker.targets.choice {
        case .display(let uuid): uuid == display.uuid
        case nil: picker.targets.displays.count == 1
        default: false
        }
    }

    @ViewBuilder private var windows: some View {
        switch picker.windows {
        case .loading: ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notPermitted:
            ContentUnavailableView {
                Label("Screen recording is not allowed", systemImage: "rectangle.dashed.badge.record")
            } description: {
                Text("Chalkcast can only list windows once you allow screen recording.")
            } actions: {
                Button("Allow Screen Recording…") { Task { await services.onboarding.ask(for: .screenRecording) } }
            }
        case .failed:
            ContentUnavailableView {
                Label("The windows could not be listed", systemImage: "macwindow.badge.plus")
            } actions: {
                Button("Try Again") { picker.reload() }
            }
        case .loaded(let list) where list.isEmpty:
            ContentUnavailableView(
                "No windows",
                systemImage: "macwindow",
                description: Text("Open the window you want to record, on this desktop, then come back.")
            )
        case .loaded(let list):
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(list) { window in
                        TargetCard(
                            title: window.title,
                            detail: window.applicationName,
                            image: picker.thumbnails["\(window.id)"],
                            icon: picker.icons[window.bundleIdentifier],
                            placeholder: "macwindow",
                            isSelected: picker.targets.choice == .window && picker.targets.window?.id == window.id
                        ) {
                            picker.choose(window)
                        }
                    }
                }
                .padding(20)
            }
        }
    }

    private var region: some View {
        VStack(spacing: 14) {
            if let region = picker.region,
                let display = picker.targets.displays.first(where: { $0.uuid == region.displayUUID })
            {
                RegionPreview(
                    region: region.rect,
                    displaySize: display.frame.size,
                    image: picker.thumbnails[display.uuid]
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(picker.targets.choice == .region ? Color.accentColor : .clear, lineWidth: 3)
                        .padding(-5)
                }
                .frame(maxWidth: 360, maxHeight: 190)
                .onTapGesture { picker.choose(region) }
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Last area")
                .accessibilityValue(picker.targets.choice == .region ? "Selected" : "")
                .accessibilityAction { picker.choose(region) }
                Text("\(Int(region.rect.width)) × \(Int(region.rect.height)) on \(display.name)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Choose Another Area…") { picker.selectRegion() }
            } else {
                Image(systemName: "rectangle.dashed")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Record only an area of the screen, such as a slide without the rest of the window.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(width: 320)
                Button("Choose Area…") { picker.selectRegion() }.controlSize(.large)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            MicrophonePicker(services: services, recording: recording).labelsHidden().frame(maxWidth: 210)
                // Below the picker without making the row higher.
                .overlay(alignment: .bottom) {
                    if picker.isListening {
                        LevelMeter(model: picker.meter).frame(height: 4).padding(.horizontal, 4).offset(y: 8)
                    }
                }
            QualityPicker(settings: services.settings).labelsHidden().frame(maxWidth: 170)
            Spacer()
            Button("Close") { picker.close() }.keyboardShortcut(.cancelAction)
            Button("Start Recording") { picker.start() }
                .keyboardShortcut(.defaultAction)
                .disabled(!picker.canStart)
        }
        .controlSize(.large)
    }
}

private struct TargetCard: View {
    let title: String
    let detail: String
    let image: CGImage?
    let icon: NSImage?
    let placeholder: String
    let isSelected: Bool
    let choose: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 8) {
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let image {
                            Image(decorative: image, scale: 2).resizable().scaledToFit()
                                .clipShape(.rect(cornerRadius: 5))
                                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                        } else {
                            Image(systemName: placeholder)
                                .font(.system(size: 40, weight: .light))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let icon { Image(nsImage: icon).resizable().frame(width: 32, height: 32).offset(x: 4, y: 4) }
                }
                .frame(height: 104)
                VStack(spacing: 2) {
                    Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(12)
            .background(background, in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2.5)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var background: AnyShapeStyle {
        if isSelected { return AnyShapeStyle(Color.accentColor.opacity(0.12)) }
        return AnyShapeStyle(.primary.opacity(isHovered ? 0.08 : 0.04))
    }
}

private struct RegionPreview: View {
    let region: CGRect
    let displaySize: CGSize
    let image: CGImage?

    var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / displaySize.width
            let frame = CGRect(
                x: region.minX * scale,
                y: region.minY * scale,
                width: region.width * scale,
                height: region.height * scale
            )
            ZStack(alignment: .topLeading) {
                if let image { Image(decorative: image, scale: 1).resizable() } else { Color.secondary.opacity(0.3) }
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: geometry.size))
                    path.addRect(frame)
                }
                .fill(.black.opacity(0.5), style: FillStyle(eoFill: true))
                Rectangle().strokeBorder(.white, lineWidth: 1.5)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
            }
        }
        .aspectRatio(displaySize.width / displaySize.height, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 5))
    }
}
