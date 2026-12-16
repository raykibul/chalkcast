import AnnotationKit
import CoreGraphics
import Foundation
import PlatformKit
import Testing

@testable import AppShell

private func line(_ y: CGFloat = 0) -> AddFigures {
    let points = [CGPoint(x: 0, y: y), CGPoint(x: 50, y: y)].map { StrokePoint(location: $0) }
    return AddFigures([Figure(kind: .line, style: .init(color: .red, width: 4), points: points)])
}

@MainActor
@Suite struct ToolSyncTests {
    private let sandbox: Sandbox
    private let settings: SettingsStore
    private let sync: ToolSync
    private let first = ToolController(document: CanvasDocument())
    private let second = ToolController(document: CanvasDocument())

    init() throws {
        sandbox = try Sandbox()
        settings = SettingsStore(defaults: sandbox.configuration.defaults)
        settings.currentTool = "arrow"
        settings.widthIndex = 2
        sync = ToolSync(settings: settings)
        sync.add(first)
        sync.add(second)
        sync.start()
    }

    @Test func newControllersTakeTheSettings() {
        #expect(first.tool == .arrow)
        #expect(first.width == .thick)
        #expect(first.color == InkColor(settings.palette[0]))
    }

    @Test func settingsReachEveryControllerLive() async {
        settings.laserDuration = 2.5
        settings.palette[0] = SettingsColor(red: 0, green: 0.5, blue: 1)
        settings.widthPresets[2] = 11
        #expect(await eventually { second.laserLifetime == 2.5 })
        for controller in [first, second] {
            #expect(controller.color == InkColor(red: 0, green: 0.5, blue: 1))
            #expect(controller.presetWidths[.thick] == 11)
        }
        #expect(settings.colorSelection == .palette(0))
    }

    @Test func keysOnOneCanvasReachTheSettingsAndTheOtherCanvas() async {
        first.perform(.selectTool(.eraser))
        first.perform(.selectColor(3))
        first.perform(.widerStroke)
        #expect(await eventually { second.tool == .eraser })
        #expect(settings.currentTool == "eraser")
        #expect(settings.colorSelection == .palette(3))
        #expect(settings.widthIndex == 3)
        #expect(second.color == first.color)
        #expect(second.width == .extraThick)
    }
}

@MainActor
@Suite struct WhiteboardStoreTests {
    private let sandbox: Sandbox
    private var folder: URL { sandbox.configuration.applicationSupportFolder }
    private var file: URL { folder.appending(path: "Whiteboard.json") }

    init() throws { sandbox = try Sandbox() }

    @Test func pagesComeBackAfterQuitting() async {
        let store = WhiteboardStore(folder: folder)
        let board = store.load()
        board.currentPage.perform(line())
        board.goToNextPage()
        board.background.board = .green
        await store.finish()
        let restored = WhiteboardStore(folder: folder).load()
        #expect(restored.pages.map(\.canvas) == board.pages.map(\.canvas))
        #expect(restored.currentPageIndex == 1)
        #expect(restored.background.board == .green)
    }

    @Test func steadyDrawingIsSavedWithoutQuitting() async {
        let store = WhiteboardStore(folder: folder, delay: .milliseconds(30))
        let board = store.load()
        // Never pauses for as long as the delay.
        for index in 0..<15 {
            board.currentPage.perform(line(CGFloat(index)))
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await eventually { FileManager.default.fileExists(atPath: file.path) })
        await store.finish()
    }

    @Test func anUntouchedBoardWritesNothing() async {
        let store = WhiteboardStore(folder: folder)
        _ = store.load()
        await store.finish()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func anUnreadableFileIsKeptAside() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("from the future".utf8).write(to: file)
        let store = WhiteboardStore(folder: folder)
        let board = store.load()
        board.currentPage.perform(line())
        await store.finish()
        let aside = folder.appending(path: "Whiteboard.unreadable.json")
        #expect(try Data(contentsOf: aside) == Data("from the future".utf8))
        #expect(WhiteboardStore(folder: folder).load().pages.map(\.canvas) == board.pages.map(\.canvas))
    }
}

@MainActor
@Suite struct AnnotationCoordinatorTests {
    // Nothing here enters draw mode, which would put a window over the whole screen.
    private let sandbox: Sandbox
    private let services: AppServices
    private var annotation: AnnotationCoordinator { services.annotation }
    private let left = Display(id: "left", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
    private let right = Display(id: "right", frame: CGRect(x: 800, y: 0, width: 800, height: 600))

    init() throws {
        sandbox = try Sandbox()
        services = sandbox.makeServices()
    }

    @Test func drawingsSurviveEveryDisplayChange() throws {
        annotation.displaysChanged(to: [left, right])
        let document = try #require(annotation.surfaces["right"]).controller.document
        document.perform(line())
        annotation.displaysChanged(to: [left])
        annotation.displaysChanged(to: [])
        var smaller = right
        smaller.frame = CGRect(x: -400, y: 0, width: 400, height: 300)
        annotation.displaysChanged(to: [smaller, left])
        #expect(annotation.surfaces["right"]?.controller.document === document)
        #expect(document.canvas.figures.count == 1)
        #expect(document.canUndo)
    }

    @Test func clearReachesOtherDisplaysOnlyIfTheActiveOneIsEmpty() throws {
        annotation.displaysChanged(to: [left, right])
        let active = try #require(annotation.activeController)
        let other = try #require(annotation.surfaces.values.map(\.controller).first { $0 !== active })
        active.document.perform(line())
        other.document.perform(line())
        annotation.clear()
        #expect(active.document.canvas.figures.isEmpty)
        #expect(other.document.canvas.figures.count == 1)
        #expect(annotation.canClear)
        annotation.clear()
        #expect(!annotation.canClear)
        annotation.undo()
        #expect(active.document.canvas.figures.count == 1)
    }

    @Test func aSavedWindowFrameIsUsedOnlyWhileReachable() {
        let saved = CGRect(x: 900, y: 100, width: 500, height: 400)
        let frame = { (displays: [Display]) in
            WhiteboardController.windowFrame(saved: saved, on: displays[0], all: displays)
        }
        #expect(frame([left, right]) == saved)
        #expect(left.frame.contains(frame([left])))
    }
}

@MainActor
@Suite struct ControlBarTests {
    private let area = CGRect(x: 0, y: 50, width: 1000, height: 700)

    @Test func theBarStaysInsideTheScreen() {
        let size = CGSize(width: 400, height: 40)
        let corners = [(-500, -500), (5000, -500), (-500, 5000), (5000, 5000), (300, 300)]
        for (x, y) in corners {
            #expect(
                area.contains(ControlBarController.fit(CGRect(origin: CGPoint(x: x, y: y), size: size), into: area))
            )
        }
    }

    @Test func aBarWiderThanTheScreenShowsItsLeftEnd() {
        let frame = ControlBarController.fit(CGRect(x: 300, y: 300, width: 1200, height: 40), into: area)
        #expect(frame.minX == area.minX)
    }
}
