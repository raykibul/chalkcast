import CoreGraphics
import Foundation
import Observation
import Testing
import os

@testable import PlatformKit

@MainActor
struct SettingsStoreTests {
    private let temporary = TemporaryDefaults()
    private var defaults: UserDefaults { temporary.defaults }

    private let allKeys = [
        "palette", "customColor", "colorSelection", "widthPresets", "widthIndex", "currentTool", "laserDuration",
        "fadePenDuration", "whiteboardColor", "whiteboardPattern", "whiteboardIsWindowed", "whiteboardWindowFrame",
        "countdown", "qualityPreset", "videoCodec",
        "showsCursor", "highlightsClicks", "recordsSystemAudio", "recordsMicrophone", "microphoneID",
        "timeLimitMinutes", "lastRegion", "cameraID", "backgroundMode", "blurStrength", "backgroundReplacement",
        "cameraOutline", "cameraOutlineColor",
        "bubbleShape", "bubbleSize", "bubbleCustomHeight", "bubblePlacements", "mirrorsCamera",
        "phoneQuarterTurns", "usesHighQualityCamera", "libraryFolder", "copiesNewRecordings",
        "showsControlBar", "controlBarPosition", "showsInDock", "librarySort",
        "hasCompletedOnboarding",
    ]

    private func expectDefaults(_ store: SettingsStore) {
        #expect(store.palette == SettingsStore.defaultPalette)
        #expect(store.palette.count == 6)
        #expect(store.colorSelection == .palette(0))
        #expect(store.currentColor == SettingsStore.defaultPalette[0])
        #expect(store.widthPresets == [2, 4, 8, 16])
        #expect(store.currentWidth == 4)
        #expect(store.currentTool == "pen")
        #expect(store.laserDuration == 1)
        #expect(store.fadePenDuration == 3)
        #expect(store.whiteboardColor == "white")
        #expect(store.whiteboardPattern == "none")
        #expect(store.countdown == .three)
        #expect(store.qualityPreset == "standard")
        #expect(store.videoCodec == "hevc")
        #expect(store.showsCursor)
        #expect(!store.highlightsClicks)
        #expect(!store.recordsSystemAudio)
        #expect(store.recordsMicrophone)
        #expect(store.microphoneID == nil)
        #expect(store.timeLimitMinutes == nil)
        #expect(store.lastRegion == nil)
        #expect(store.cameraID == nil)
        #expect(store.backgroundMode == .none)
        #expect(store.blurStrength == 0.5)
        #expect(store.cameraOutline == "none")
        #expect(store.cameraOutlineColor == SettingsColor(red: 1, green: 1, blue: 1))
        #expect(store.bubbleShape == "circle")
        #expect(store.bubbleSize == "medium")
        #expect(store.bubbleCustomHeight == nil)
        #expect(store.bubblePlacements.isEmpty)
        #expect(!store.mirrorsCamera)
        #expect(store.phoneQuarterTurns == 0)
        #expect(!store.usesHighQualityCamera)
        #expect(store.copiesNewRecordings)
        #expect(store.libraryFolder.path(percentEncoded: false).hasSuffix("/Movies/Chalkcast/"))
        #expect(!store.whiteboardIsWindowed)
        #expect(store.whiteboardWindowFrame == nil)
        #expect(store.showsControlBar)
        #expect(store.controlBarPosition == nil)
        #expect(store.librarySort == "newestFirst")
        #expect(!store.showsInDock)
        #expect(!store.hasCompletedOnboarding)
    }

    @Test func windowPlacesAreKept() {
        let store = SettingsStore(defaults: defaults)
        store.whiteboardWindowFrame = CGRect(x: -300, y: 20, width: 800, height: 600)
        store.controlBarPosition = WindowPosition(displayUUID: "A", center: CGPoint(x: 1.5, y: 0.25))
        let next = SettingsStore(defaults: defaults)
        #expect(next.whiteboardWindowFrame == CGRect(x: -300, y: 20, width: 800, height: 600))
        #expect(next.controlBarPosition == WindowPosition(displayUUID: "A", center: CGPoint(x: 1, y: 0.25)))
    }

    @Test func emptyDefaultsGiveTheSpecsDefaults() {
        expectDefaults(SettingsStore(defaults: defaults))
    }

    @Test func valuesOfTheWrongTypeFallBackToDefaults() {
        for key in allKeys { defaults.set(["not": "usable"], forKey: key) }
        expectDefaults(SettingsStore(defaults: defaults))
    }

    @Test func damagedDataFallsBackToDefaults() {
        for key in allKeys { defaults.set(Data("{broken".utf8), forKey: key) }
        expectDefaults(SettingsStore(defaults: defaults))
    }

    @Test func everyChangeSurvivesARelaunch() {
        let store = SettingsStore(defaults: defaults)
        let green = SettingsColor(red: 0, green: 1, blue: 0)
        let region = SavedRegion(displayUUID: "D", rect: CGRect(x: 1, y: 2, width: 300, height: 200))
        let placements = [
            BubblePlacement(displayUUID: "D", center: CGPoint(x: 0.25, y: 0.75), size: "small", customHeight: 200),
            BubblePlacement(center: CGPoint(x: 0.9, y: 0.1), corner: "bottomRight", size: "large"),
        ]
        store.palette[2] = green
        store.customColor = green
        store.colorSelection = .custom
        store.widthPresets[3] = 30
        store.widthIndex = 3
        store.currentTool = "laser"
        store.laserDuration = 2.5
        store.fadePenDuration = 5
        store.whiteboardColor = "green"
        store.whiteboardPattern = "grid"
        store.countdown = .off
        store.qualityPreset = "native"
        store.videoCodec = "h264"
        store.showsCursor = false
        store.highlightsClicks = true
        store.recordsSystemAudio = true
        store.recordsMicrophone = false
        store.microphoneID = "mic"
        store.timeLimitMinutes = 45
        store.lastRegion = region
        store.cameraID = "cam"
        store.backgroundMode = .replace
        store.blurStrength = 0.8
        store.backgroundReplacement = .image(URL(filePath: "/tmp/board.png"))
        store.cameraOutline = "glow"
        store.cameraOutlineColor = green
        store.bubbleShape = "roundedRect"
        store.bubbleSize = "large"
        store.bubbleCustomHeight = 222
        store.bubblePlacements = placements
        store.mirrorsCamera = true
        store.phoneQuarterTurns = 7
        store.usesHighQualityCamera = true
        store.copiesNewRecordings = false
        store.libraryFolder = URL(filePath: "/Volumes/Disk 1/Lektionen ü", directoryHint: .isDirectory)
        store.librarySort = "title"
        store.showsInDock = true
        store.hasCompletedOnboarding = true

        let next = SettingsStore(defaults: defaults)
        #expect(next.palette[2] == green)
        #expect(next.currentColor == green)
        #expect(next.currentWidth == 30)
        #expect(next.currentTool == "laser")
        #expect(next.laserDuration == 2.5)
        #expect(next.fadePenDuration == 5)
        #expect(next.whiteboardColor == "green")
        #expect(next.whiteboardPattern == "grid")
        #expect(next.countdown == .off)
        #expect(next.qualityPreset == "native")
        #expect(next.videoCodec == "h264")
        #expect(!next.showsCursor)
        #expect(next.highlightsClicks)
        #expect(next.recordsSystemAudio)
        #expect(!next.recordsMicrophone)
        #expect(next.microphoneID == "mic")
        #expect(next.timeLimitMinutes == 45)
        #expect(next.lastRegion == region)
        #expect(next.cameraID == "cam")
        #expect(next.backgroundMode == .replace)
        #expect(next.blurStrength == 0.8)
        #expect(next.backgroundReplacement == .image(URL(filePath: "/tmp/board.png")))
        #expect(next.cameraOutline == "glow")
        #expect(next.cameraOutlineColor == green)
        #expect(next.bubbleShape == "roundedRect")
        #expect(next.bubbleSize == "large")
        #expect(next.bubbleCustomHeight == 222)
        #expect(next.bubblePlacements == placements)
        #expect(next.mirrorsCamera)
        #expect(next.phoneQuarterTurns == 3)
        #expect(next.usesHighQualityCamera)
        #expect(!next.copiesNewRecordings)
        #expect(next.libraryFolder.path(percentEncoded: false) == "/Volumes/Disk 1/Lektionen ü/")
        #expect(next.librarySort == "title")
        #expect(next.showsInDock)
        #expect(next.hasCompletedOnboarding)

        // Going back to "system default" has to persist too.
        next.microphoneID = nil
        next.bubblePlacements = []
        let last = SettingsStore(defaults: defaults)
        #expect(last.microphoneID == nil)
        #expect(last.bubblePlacements.isEmpty)
    }

    @Test func bubblePlacementsKeepTheNewestPerDisplayInRange() {
        let store = SettingsStore(defaults: defaults)
        store.bubblePlacements = [
            BubblePlacement(displayUUID: "A", center: CGPoint(x: 3, y: -5), size: "small", customHeight: 5),
            BubblePlacement(displayUUID: "B", center: .zero, size: "large"),
            BubblePlacement(displayUUID: "A", center: .zero, size: "large"),
        ]
        #expect(
            store.bubblePlacements == [
                BubblePlacement(displayUUID: "A", center: CGPoint(x: 2, y: -1), size: "small", customHeight: 120),
                BubblePlacement(displayUUID: "B", center: .zero, size: "large"),
            ]
        )
        store.bubblePlacements = (0..<50).map { BubblePlacement(displayUUID: "\($0)", center: .zero, size: "small") }
        #expect(store.bubblePlacements.count == 20)
    }

    @Test func assignedValuesAreKeptInRange() {
        let store = SettingsStore(defaults: defaults)
        store.widthIndex = 9
        #expect(store.widthIndex == 3)
        store.widthIndex -= 10
        #expect(store.widthIndex == 0)
        store.palette = [SettingsColor(red: 5, green: 0, blue: 0)]
        #expect(store.palette == SettingsStore.defaultPalette)
        store.widthPresets = []
        #expect(store.widthPresets == SettingsStore.defaultWidthPresets)
        store.colorSelection = .palette(6)
        #expect(store.currentColor == store.palette[0])
        store.blurStrength = .nan
        #expect(store.blurStrength == 0)
        store.bubbleCustomHeight = 10
        #expect(store.bubbleCustomHeight == 120)
        store.timeLimitMinutes = 0
        #expect(store.timeLimitMinutes == 1)
    }

    @Test func nonFiniteValuesLeaveTheSettingUnchanged() {
        let store = SettingsStore(defaults: defaults)
        let region = SavedRegion(rect: CGRect(x: 1, y: 2, width: 300, height: 200))
        let choice = BackgroundChoice.color(SettingsColor(red: 0, green: 0, blue: 1))
        store.lastRegion = region
        store.backgroundReplacement = choice
        store.lastRegion = SavedRegion(rect: .null)
        store.backgroundReplacement = .color(SettingsColor(red: .nan, green: 0, blue: 0))
        for reader in [store, SettingsStore(defaults: defaults)] {
            #expect(reader.lastRegion == region)
            #expect(reader.backgroundReplacement == choice)
        }
    }

    @Test func storedValuesOutOfRangeAreRepairedOnReading() throws {
        defaults.set(99, forKey: "widthIndex")
        defaults.set(-4.0, forKey: "laserDuration")
        defaults.set(4, forKey: "countdown")
        defaults.set("relative/path", forKey: "libraryFolder")
        defaults.set(try JSONEncoder().encode(ColorSelection.palette(-1)), forKey: "colorSelection")
        let store = SettingsStore(defaults: defaults)
        #expect(store.currentWidth == 16)
        #expect(store.laserDuration == 0.2)
        #expect(store.countdown == .three)
        #expect(store.libraryFolder == SettingsStore.defaultLibraryFolder)
        #expect(store.currentColor == SettingsStore.defaultPalette[0])
    }

    @Test func rawStringsConvertToTheOtherModulesEnum() {
        enum Codec: String { case hevc, h264 }
        let store = SettingsStore(defaults: defaults)
        store.videoCodec = "h264"
        #expect(store.value(\.videoCodec, default: Codec.hevc) == .h264)
        store.videoCodec = "removed-in-a-later-version"
        #expect(store.value(\.videoCodec, default: Codec.hevc) == .hevc)
    }

    @Test func onlyReadersOfAChangedSettingAreNotified() {
        let store = SettingsStore(defaults: defaults)
        let notified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.currentColor
        } onChange: {
            notified.withLock { $0 = true }
        }
        store.blurStrength = 0.9
        store.colorSelection = .palette(0)
        #expect(!notified.withLock { $0 })
        store.palette[0] = SettingsColor(red: 0, green: 0, blue: 1)
        #expect(notified.withLock { $0 })
    }
}
