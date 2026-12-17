import AVFoundation
import Foundation
import Synchronization
import Testing

@testable import CaptureKit

private func seconds(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 1_000_000) }

@Suite struct QualityTests {
    @Test(arguments: [
        (QualityPreset.standard, CGSize(width: 3840, height: 2160), CGSize(width: 1920, height: 1080)),
        (.smooth, CGSize(width: 2560, height: 1440), CGSize(width: 1920, height: 1080)),
        (.small, CGSize(width: 3024, height: 1964), CGSize(width: 1108, height: 720)),
        (.standard, CGSize(width: 3440, height: 1440), CGSize(width: 1920, height: 804)),
        (.standard, CGSize(width: 2160, height: 3840), CGSize(width: 1080, height: 1920)),
        (.standard, CGSize(width: 641, height: 401), CGSize(width: 642, height: 402)),
        (.native, CGSize(width: 5120, height: 2880), CGSize(width: 5120, height: 2880)),
    ])
    func videoSizeFitsThePreset(preset: QualityPreset, source: CGSize, expected: CGSize) {
        #expect(preset.videoSize(for: source) == expected)
    }

    @Test func sizesAreEvenAndKeepTheShape() {
        for width in stride(from: 301.0, to: 6000, by: 377) {
            for height in stride(from: 303.0, to: 4000, by: 291) {
                for preset in QualityPreset.allCases {
                    let size = preset.videoSize(for: CGSize(width: width, height: height))
                    #expect(size.width.truncatingRemainder(dividingBy: 2) == 0)
                    #expect(size.height.truncatingRemainder(dividingBy: 2) == 0)
                    // Each side is at most one pixel off the exact shape.
                    #expect(abs(size.width - size.height * width / height) <= 1 + width / height)
                }
            }
        }
    }

    @Test func bitratesFollowTheSpec() {
        #expect(QualityPreset.allCases.map { $0.bitrate(for: .hevc) } == [2_000_000, 4_000_000, 6_000_000, 8_000_000])
        #expect(
            QualityPreset.allCases.map { $0.bitrate(for: .h264) } == [3_500_000, 7_000_000, 10_000_000, 14_000_000]
        )
        #expect(QualityPreset.allCases.map(\.framesPerSecond) == [30, 30, 60, 30])
    }

    @Test func regionsAreClampedToTheDisplay() throws {
        let display = CGSize(width: 1000, height: 500)
        let inside = try CapturePicture.clampedRegion(
            CGRect(x: 900, y: 400, width: 300, height: 300),
            displaySize: display
        )
        #expect(inside == CGRect(x: 900, y: 400, width: 100, height: 100))
        #expect(throws: RecordingError.targetUnavailable) {
            try CapturePicture.clampedRegion(CGRect(x: 2000, y: 0, width: 10, height: 10), displaySize: display)
        }
    }
}

@Suite struct TimelineTests {
    @Test func pausesAreRemoved() {
        var timeline = RecordingTimeline()
        timeline.open(at: seconds(100))
        timeline.close(at: seconds(110))
        timeline.open(at: seconds(150))
        #expect(timeline.fileTime(for: seconds(99)) == nil)
        #expect(timeline.fileTime(for: seconds(105)) == seconds(5))
        #expect(timeline.fileTime(for: seconds(110)) == nil)
        #expect(timeline.fileTime(for: seconds(130)) == nil)
        #expect(timeline.fileTime(for: seconds(150)) == seconds(10))
        #expect(timeline.fileTime(for: seconds(151)) == seconds(11))
        #expect(timeline.duration(at: seconds(160)) == seconds(20))
        timeline.close(at: seconds(160))
        #expect(timeline.duration(at: seconds(500)) == seconds(20))
    }

    @Test func samplesAreCutAtPauses() {
        var timeline = RecordingTimeline()
        timeline.open(at: seconds(10))
        timeline.close(at: seconds(11))
        timeline.open(at: seconds(11.5))
        let pieces = timeline.pieces(from: seconds(9.5), to: seconds(12))
        #expect(pieces.map(\.sourceStart) == [seconds(10), seconds(11.5)])
        #expect(pieces.map(\.sourceEnd) == [seconds(11), seconds(12)])
        #expect(pieces.map(\.fileStart) == [seconds(0), seconds(1)])
        #expect(timeline.pieces(from: seconds(11.1), to: seconds(11.2)).isEmpty)
    }

    @Test func resumeNeverRunsBackwards() {
        var timeline = RecordingTimeline()
        timeline.open(at: seconds(10))
        timeline.close(at: seconds(20))
        timeline.open(at: seconds(19))
        #expect(timeline.fileTime(for: seconds(20)) == seconds(10))
        #expect(timeline.fileTime(for: seconds(19.5)) == seconds(9.5))
    }
}

@Suite struct AudioPlacerTests {
    @Test func jitterIsIgnored() {
        var placer = AudioPlacer()
        #expect(placer.place(at: 0, count: 1000, segment: 0) == .init())
        #expect(placer.place(at: 1050, count: 1000, segment: 0) == .init())
        #expect(placer.place(at: 1950, count: 1000, segment: 0) == .init())
        #expect(placer.position == 3000)
    }

    @Test func gapsAreFilledAndOverlapsCut() {
        var placer = AudioPlacer()
        _ = placer.place(at: 0, count: 1000, segment: 0)
        #expect(placer.place(at: 11_000, count: 1000, segment: 0) == .init(silence: 10_000))
        #expect(placer.place(at: 8000, count: 5000, segment: 0) == .init(skip: 4000))
        #expect(placer.place(at: 0, count: 1000, segment: 0) == .init(skip: 1000))
        #expect(placer.position == 13_000)
    }

    @Test func newSegmentsStartExactly() {
        var placer = AudioPlacer()
        _ = placer.place(at: 0, count: 1000, segment: 0)
        #expect(placer.place(at: 1010, count: 1000, segment: 1) == .init(silence: 10))
        #expect(placer.place(at: 2000, count: 1000, segment: 2) == .init(skip: 10))
    }

    /// An hour with a device clock that is off by 100 parts per million.
    @Test(arguments: [-0.0001, 0.0001]) func clockDriftIsCorrected(drift: Double) {
        var placer = AudioPlacer()
        var time = 0.0
        var worst = 0.0
        for _ in 0..<168_750 {
            let placement = placer.place(at: Int64(time.rounded()), count: 1024, segment: 0)
            #expect(placement.silence == 0 && placement.skip <= 1)
            time += 1024 * (1 + drift)
            worst = max(worst, abs(Double(placer.position) - time))
        }
        #expect(worst < 110)  // frames, 2.3 ms
    }
}

@Suite struct FileTests {
    @Test func namesFollowTheSpecAndAreSafe() throws {
        let date = Date(timeIntervalSince1970: 1_781_000_000)
        let utc = try #require(TimeZone(identifier: "UTC"))
        func name(_ title: String) -> String { RecordingFiles.baseName(title: title, date: date, timeZone: utc) }
        #expect(name("Algebra") == "2026-06-09 10.13 – Algebra")
        #expect(name("  ") == "2026-06-09 10.13 – Lesson")
        #expect(name("1/2: a\nb") == "2026-06-09 10.13 – 1-2- a-b")
        #expect(name(String(repeating: "বাংলা", count: 100)).utf8.count < 230)
    }

    @Test func movingNeverOverwrites() throws {
        let library = try TemporaryLibrary()
        for content in ["first", "second", "third"] {
            let file = library.url.appending(path: "new.txt")
            try Data(content.utf8).write(to: file)
            let moved = try RecordingFiles.move(file, into: library.url, baseName: "Lesson 100%")
            #expect(try String(contentsOf: moved, encoding: .utf8) == content)
        }
        #expect(Set(library.files) == ["Lesson 100%.txt", "Lesson 100% 2.txt", "Lesson 100% 3.txt"])
    }

    @Test func screenshotsAreSavedAsPNG() throws {
        let library = try TemporaryLibrary()
        let context = try #require(
            CGContext(
                data: nil,
                width: 40,
                height: 30,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        let image = try #require(context.makeImage())
        let first = try Screenshotter.save(image, to: library.url)
        let second = try Screenshotter.save(image, to: library.url)
        #expect(first != second)
        #expect(library.files.count == 2)
        #expect(try Data(contentsOf: second).starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }
}

@Test func formatsAreConvertedToMono48k() throws {
    let stream = AudioStreamBasicDescription(
        mSampleRate: 44_100,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
        mBytesPerPacket: 16,
        mFramesPerPacket: 1,
        mBytesPerFrame: 16,
        mChannelsPerFrame: 4,
        mBitsPerChannel: 32,
        mReserved: 0
    )
    let format = try CMAudioFormatDescription(audioStreamBasicDescription: stream)
    let normalizer = AudioNormalizer(channels: 1)
    var total = 0
    for index in 0..<100 {
        let samples = [Float](repeating: 0.5, count: 441 * 4)
        let time = CMTime(value: Int64(index), timescale: 100)
        let buffer = try #require(CMSampleBuffer.pcm(samples, frames: 441, format: format, at: time))
        let output = try #require(normalizer.convert(buffer))
        total += output.count
        if index > 2 { #expect(abs(AudioLevel(samples: output).rms - 0.5) < 0.01) }
    }
    #expect(abs(total - 48_000) < 100)
}

@Suite struct WaitingTests {
    @Test func waitingEndsAtTheDeadline() async {
        let slow = Task { try? await Task.sleep(for: .seconds(60)) }
        defer { slow.cancel() }
        let start = ContinuousClock.now
        #expect(await outcome(of: slow, by: start + .milliseconds(100)) == nil)
        #expect(ContinuousClock.now - start < .seconds(20))
        #expect(!slow.isCancelled)
        #expect(await outcome(of: Task { 7 }, by: .now + .seconds(30)) == .success(7))
    }

    @Test func finishingLimitGrowsWithTheFile() {
        #expect(RecordingFiles.finishingLimit(bytes: 0, secondsToMix: 0) == .seconds(30))
        #expect(RecordingFiles.finishingLimit(bytes: 1_900_000_000, secondsToMix: 0) == .seconds(220))
        #expect(RecordingFiles.finishingLimit(bytes: 100_000_000, secondsToMix: 3 * 3600) == .seconds(400))
    }
}

@Suite struct LatestSettingTests {
    /// Stands in for something slow, such as changing the filter of a running stream.
    private actor Target {
        var applied: [Int] = []
        private var isOpen: Bool
        init(isOpen: Bool) { self.isOpen = isOpen }
        func open() { isOpen = true }
        func apply(_ value: Int) async throws {
            while !isOpen { try await Task.sleep(for: .milliseconds(5)) }
            applied.append(value)
            if value < 0 { throw RecordingError.targetUnavailable }
        }
    }

    @Test func valuesFromBeforeTheStartAreApplied() async throws {
        let target = Target(isOpen: true)
        let setting = LatestSetting<Int>()
        try await setting.set(1)
        try await setting.set(2)
        #expect(await target.applied.isEmpty)
        try await setting.start { try await target.apply($0) }
        #expect(await target.applied == [2])
        try await setting.set(3)
        #expect(await target.applied == [2, 3])
    }

    @Test func overlappingCallsEndWithTheLatest() async throws {
        let target = Target(isOpen: false)
        let setting = LatestSetting<Int>()
        try await setting.start { try await target.apply($0) }
        var calls: [Task<Void, any Error>] = []
        for value in 1...5 {
            calls.append(Task { try await setting.set(value) })
            try await Task.sleep(for: .milliseconds(50))
        }
        await target.open()
        for call in calls { try await call.value }
        #expect(await target.applied == [1, 5])
    }

    @Test func failuresAreReported() async throws {
        let target = Target(isOpen: true)
        let setting = LatestSetting<Int>()
        try await setting.start { try await target.apply($0) }
        await #expect(throws: RecordingError.targetUnavailable) { try await setting.set(-1) }
        try await setting.set(4)
        #expect(await target.applied == [-1, 4])
    }

    /// The window of a lesson may stand still after the one update that failed.
    @Test func aFailedValueIsTriedAgainAndReportedIfThatLasts() async throws {
        let failures = Mutex(1)
        let applied = Mutex<[Int]>([])
        let reports = Mutex<[Bool]>([])
        let setting = LatestSetting<Int>()
        try await setting.start { value in
            try failures.withLock {
                guard $0 == 0 else {
                    $0 -= 1
                    throw RecordingError.targetUnavailable
                }
            }
            applied.withLock { $0.append(value) }
        }
        let trying = Task {
            await setting.keepTrying(every: .milliseconds(10), patience: .milliseconds(300)) { works in
                reports.withLock { $0.append(works) }
            }
        }
        func wait(until condition: () -> Bool) async throws {
            for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        }
        try? await setting.set(1)
        try await wait { applied.withLock { $0 == [1] } }
        #expect(applied.withLock { $0 } == [1])
        #expect(reports.withLock { $0.isEmpty }, "one failure is nothing to tell")

        failures.withLock { $0 = .max }
        try? await setting.set(2)
        try await wait { reports.withLock { $0 == [false] } }
        #expect(reports.withLock { $0 } == [false])
        failures.withLock { $0 = 0 }
        try await wait { reports.withLock { $0.count == 2 } }
        #expect(reports.withLock { $0 } == [false, true] && applied.withLock { $0 } == [1, 2])
        trying.cancel()
        await trying.value
    }
}

@Suite struct SharedSettingsTests {
    private struct Settings: Equatable {
        var microphone = "old"
        var position = 0
    }

    @Test func aFailedChangeIsForgotten() async throws {
        let applied = Mutex<[Settings]>([])
        let settings = SharedSettings(Settings()) { new in
            // Long enough for the others to ask meanwhile.
            try await Task.sleep(for: .milliseconds(20))
            applied.withLock { $0.append(new) }
            if new.microphone == "broken" { throw RecordingError.noMicrophone }
        }
        for _ in 1...2 {
            await #expect(throws: RecordingError.noMicrophone, "also when it is asked for again") {
                try await settings.change { $0.microphone = "broken" }
            }
        }
        #expect(await settings.current.microphone == "old")
        try await settings.change { $0.position = 1 }
        #expect(applied.withLock { $0.last } == Settings(microphone: "old", position: 1))
        async let first: Void = settings.change { $0.position = 2 }
        async let second: Void = settings.change { $0.microphone = "new" }
        _ = try await (first, second)
        #expect(await settings.current == Settings(microphone: "new", position: 2))
        let count = applied.withLock { $0.count }
        try await settings.change { $0.microphone = "new" }
        #expect(applied.withLock { $0.count } == count, "nothing to do")
    }
}
