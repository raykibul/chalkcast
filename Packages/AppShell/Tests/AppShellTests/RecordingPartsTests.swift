import AppKit
import CaptureKit
import PlatformKit
import SwiftUI
import Testing

@testable import AppShell

@Suite struct RegionSelectionTests {
    private let bounds = CGSize(width: 1000, height: 800)
    private let rect = CGRect(x: 100, y: 100, width: 300, height: 200)

    private func drag(_ selection: inout RegionSelection, from start: CGPoint, to end: CGPoint) {
        selection.beginDrag(at: start)
        selection.continueDrag(to: end)
        selection.endDrag()
    }

    @Test func draggingInAnyDirectionMakesARectangle() {
        var selection = RegionSelection(bounds: bounds)
        drag(&selection, from: CGPoint(x: 500, y: 400), to: CGPoint(x: 200, y: 150))
        #expect(selection.rect == CGRect(x: 200, y: 150, width: 300, height: 250))
    }

    @Test func draggingOutsideTheDisplayStopsAtItsEdge() {
        var selection = RegionSelection(bounds: bounds)
        drag(&selection, from: CGPoint(x: 800, y: 600), to: CGPoint(x: 1500, y: 1500))
        #expect(selection.rect == CGRect(x: 800, y: 600, width: 200, height: 200))
        selection = RegionSelection(bounds: bounds, rect: rect)
        drag(&selection, from: CGPoint(x: 250, y: 200), to: CGPoint(x: -500, y: 2000))
        #expect(selection.rect == CGRect(x: 0, y: 600, width: 300, height: 200))
    }

    @Test func aTinyDragKeepsWhatWasThere() {
        var selection = RegionSelection(bounds: bounds, rect: rect)
        drag(&selection, from: CGPoint(x: 700, y: 700), to: CGPoint(x: 705, y: 703))
        #expect(selection.rect == rect)
        selection = RegionSelection(bounds: bounds)
        drag(&selection, from: CGPoint(x: 700, y: 700), to: CGPoint(x: 705, y: 703))
        #expect(selection.rect == nil)
    }

    @Test(arguments: RegionSelection.Handle.allCases)
    func handlesMoveOnlyTheirEdges(handle: RegionSelection.Handle) throws {
        var selection = RegionSelection(bounds: bounds, rect: rect)
        let start = RegionSelection.center(of: handle, in: rect)
        #expect(selection.part(at: start) == .handle(handle))
        drag(&selection, from: start, to: CGPoint(x: start.x + 20, y: start.y + 10))
        let result = try #require(selection.rect)
        #expect(result.minX == (handle.unit.x == 0 ? 120 : 100))
        #expect(result.maxX == (handle.unit.x == 1 ? 420 : 400))
        #expect(result.minY == (handle.unit.y == 0 ? 110 : 100))
        #expect(result.maxY == (handle.unit.y == 1 ? 310 : 300))
    }

    @Test func resizingNeverTurnsTheRectangleInsideOut() throws {
        var selection = RegionSelection(bounds: bounds, rect: rect)
        drag(&selection, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 900, y: 700))
        let side = RegionSelection.minimumSide
        #expect(selection.rect == CGRect(x: 400 - side, y: 300 - side, width: side, height: side))
    }

    @Test func arrowKeysStayOnTheDisplay() {
        var selection = RegionSelection(bounds: bounds, rect: rect)
        selection.nudge(x: -500, y: 10)
        #expect(selection.rect == CGRect(x: 0, y: 110, width: 300, height: 200))
        selection.nudge(x: 5000, y: 0, resizing: true)
        #expect(selection.rect == CGRect(x: 0, y: 110, width: 1000, height: 200))
    }

    @Test func aRegionThatNoLongerFitsIsNotOffered() {
        #expect(RegionSelection(bounds: bounds, rect: CGRect(x: 900, y: 0, width: 300, height: 200)).rect == nil)
    }
}

@MainActor
@Suite struct RegionSelectorTests {
    private let display = RecordableDisplay(
        id: 1,
        uuid: "main",
        name: "Main",
        frame: CGRect(x: 0, y: 0, width: 1000, height: 800),
        visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 780)
    )

    private func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: code
            )
        )
    }

    @Test func escapeCancelsAndRemovesTheWindows() throws {
        let selector = RegionSelector { _ in }
        var results: [SavedRegion?] = []
        selector.open(on: [display], startingWith: nil) { results.append($0) }
        #expect(selector.isOpen)
        selector.views[0].keyDown(with: try key(53, "\u{1b}"))
        #expect(results == [nil])
        #expect(!selector.isOpen && selector.views.isEmpty)
    }

    @Test func returnTakesTheLastRegion() throws {
        let region = SavedRegion(displayUUID: "main", rect: CGRect(x: 10, y: 20, width: 300, height: 200))
        let selector = RegionSelector { _ in }
        var results: [SavedRegion?] = []
        selector.open(on: [display], startingWith: region) { results.append($0) }
        selector.views[0].keyDown(with: try key(36, "\r"))
        #expect(results == [region])
    }
}

@MainActor
@Suite struct RecordingTargetsTests {
    private struct Catalog: TargetCatalog {
        var list: [RecordableWindow]
        func windows() async throws -> [RecordableWindow] { list }
        func thumbnail(of target: CaptureTarget, showing windowIDs: [CGWindowID]) async -> CGImage? { nil }
    }

    private func display(_ id: CGDirectDisplayID, x: CGFloat = 0) -> RecordableDisplay {
        let frame = CGRect(x: x, y: 0, width: 1000, height: 800)
        return RecordableDisplay(id: id, uuid: "d\(id)", name: "Display \(id)", frame: frame, visibleFrame: frame)
    }

    private let window = RecordableWindow(
        id: 7,
        title: "Slides",
        applicationName: "Keynote",
        bundleIdentifier: "x",
        frame: CGRect(x: 1100, y: 100, width: 400, height: 300)
    )

    private func make(
        _ displays: [RecordableDisplay],
        windows: [RecordableWindow] = []
    ) throws -> (RecordingTargets, SettingsStore) {
        let name = "test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let settings = SettingsStore(defaults: defaults)
        return (RecordingTargets(settings: settings, catalog: Catalog(list: windows), displays: { displays }), settings)
    }

    @Test func theOnlyDisplayNeedsNoChoiceButTwoDo() async throws {
        let (single, _) = try make([display(1)])
        guard case .ready(let target) = try await single.resolve() else { throw RecordingError.targetUnavailable }
        #expect(target.capture == .display(1))
        let (double, _) = try make([display(1), display(2, x: 1000)])
        #expect(try await double.resolve() == .needsChoice(reason: nil))
    }

    @Test func aMissingDisplayIsNeverReplacedSilently() async throws {
        let (targets, settings) = try make([display(1)])
        settings.recordingTarget = .display(uuid: "gone")
        guard case .needsChoice(let reason) = try await targets.resolve() else {
            throw RecordingError.targetUnavailable
        }
        #expect(reason != nil)
    }

    @Test func aWindowIsFoundOnItsDisplay() async throws {
        let (targets, _) = try make([display(1), display(2, x: 1000)], windows: [window])
        targets.choose(window)
        guard case .ready(let target) = try await targets.resolve() else { throw RecordingError.targetUnavailable }
        #expect(target.capture == .window(7))
        #expect(target.display.id == 2)
        #expect(target.area == CGRect(x: 1100, y: 400, width: 400, height: 300))
        let (later, _) = try make([display(1)])
        later.choose(window)
        guard case .needsChoice = try await later.resolve() else { throw RecordingError.targetUnavailable }
    }

    @Test func aRegionIsPlacedFromTheTopLeft() async throws {
        let (targets, _) = try make([display(1), display(2, x: 1000)])
        targets.choose(SavedRegion(displayUUID: "d2", rect: CGRect(x: 10, y: 20, width: 300, height: 200)))
        guard case .ready(let target) = try await targets.resolve() else { throw RecordingError.targetUnavailable }
        #expect(target.capture == .region(2, CGRect(x: 10, y: 20, width: 300, height: 200)))
        #expect(target.area == CGRect(x: 1010, y: 580, width: 300, height: 200))
    }
}

@Suite struct RecordingStorageTests {
    @Test func aMissingDriveIsReportedAndNothingIsCreated() async {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let problem = await Preflight.storageProblem(folder: folder) { _ in throw DiskSpaceError.volumeMissing }
        #expect(problem == .driveMissing)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aLockedFolderIsReported() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        #expect(await Preflight.storageProblem(folder: folder) { _ in .max } == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        #expect(await Preflight.storageProblem(folder: folder) { _ in .max } == .folderNotWritable)
        let inside = folder.appending(path: "new")
        #expect(await Preflight.storageProblem(folder: inside) { _ in .max } == .folderNotWritable)
    }
}

@MainActor
@Suite struct RecordingPresentationTests {
    @Test func timerShowsHoursOnlyWhenNeeded() {
        #expect(RecordingTimer.text(65) == "01:05")
        #expect(RecordingTimer.text(3725) == "1:02:05")
    }

    @Test func onlyVisibleStutterIsReported() {
        func isStuttering(written: Int, repeated: Int, dropped: Int) -> Bool {
            var later = RecordingStatistics()
            later.framesWritten = 1000 + written
            later.framesRepeated = 1000 + repeated
            later.framesDropped = 100 + dropped
            var earlier = RecordingStatistics()
            (earlier.framesWritten, earlier.framesRepeated, earlier.framesDropped) = (1000, 1000, 100)
            return RecordingCoordinator.isStuttering(from: earlier, to: later)
        }
        #expect(!isStuttering(written: 0, repeated: 5, dropped: 1), "a still slide")
        #expect(!isStuttering(written: 20, repeated: 120, dropped: 6), "repeated frames count as shown")
        #expect(!isStuttering(written: 150, repeated: 0, dropped: 6))
        #expect(isStuttering(written: 140, repeated: 0, dropped: 10))
    }

    @Test func aRecordingThatEndedEarlySaysOnlyWhatIsTrue() {
        func message(_ error: RecordingError, isDisplayGone: Bool = false) -> String? {
            RecordingCoordinator.notice(for: .ended(error), isDisplayGone: isDisplayGone)?.message
        }
        #expect(message(.targetUnavailable)?.contains("went away") == true)
        #expect(message(.captureStopped("x"), isDisplayGone: true)?.contains("went away") == true)
        #expect(message(.captureStopped("x"))?.contains("went away") == false)
        #expect(message(.captureStoppedByUser) == nil)
    }

    @Test func thePickersReasonGoesAwayWithAnotherChoice() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let services = AppServices(
            configuration: try LaunchConfiguration(arguments: ["Chalkcast", "--sandbox", folder.path])
        )
        var environment = RecordingEnvironment.standard(for: services.configuration)
        environment.orderFront = { _ in }
        let recording = RecordingCoordinator(services: services, environment: environment)
        let picker = recording.picker
        defer { picker.close() }
        picker.show(reason: "Not connected")
        #expect(picker.reason == "Not connected")
        picker.tab = .window
        #expect(picker.reason == nil)
        picker.close()
        picker.show(reason: "Not connected")
        picker.choose(SampleTargetCatalog().sampleWindows[0])
        #expect(picker.reason == nil)
    }

    @Test func everySymbolExists() {
        let phases: [RecordingPhase] = [.notRecording, .preparing, .countdown, .recording, .paused, .finalizing]
        let problems: [RecordingProblem] = [
            .microphoneSilent, .microphoneLost(switchedToDefault: true), .microphoneLost(switchedToDefault: false),
            .lowDiskSpace(freeBytes: 0), .driveMissing, .droppingFrames, .windowMissing,
        ]
        let names =
            phases.map(MenuBarIcon.symbol) + problems.map(\.notice.symbol) + [
                "display.trianglebadge.exclamationmark", "rectangle.dashed.badge.record", "externaldrive.badge.xmark",
                "folder.badge.questionmark", "internaldrive", "film.stack", "arrow.counterclockwise", "timer", "film",
                "rectangle.inset.filled.badge.record", "camera.viewfinder", "mic.badge.xmark", "macwindow.badge.plus",
                "record.circle", "pencil.and.scribble", "rectangle.dashed", "hand.raised", "checklist", "stop.circle",
            ]
        for name in names {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }
}
