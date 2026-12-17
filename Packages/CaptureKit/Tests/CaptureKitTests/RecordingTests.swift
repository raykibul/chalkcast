import AVFoundation
import Foundation
import Testing

@testable import CaptureKit

/// Whole recordings from synthetic input, checked by reading the files back.
@Suite(.serialized) struct RecordingTests {
    @Test(arguments: [(QualityPreset.small, VideoCodec.hevc), (.standard, .h264), (.smooth, .hevc), (.native, .h264)])
    func fileMatchesTheConfiguration(preset: QualityPreset, codec: VideoCodec) async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.screenSize = CGSize(width: 2560, height: 1600)
        let rig = Rig(library.configuration(preset: preset, codec: codec, systemAudio: true), script: script)
        try await rig.begin()
        await rig.advance(5.3)
        let recording = try await rig.session.stop()

        #expect(recording.url.pathExtension == "mp4")
        #expect(library.files == [recording.url.lastPathComponent])
        #expect(library.inProgress.isEmpty)
        #expect(abs(recording.duration - 5.3) < 0.001)
        #expect(recording.statistics.framesDropped == 0)

        let movie = try await Movie(recording.url)
        let size = preset.videoSize(for: script.screenSize)
        #expect(movie.size == size && recording.videoSize == size)
        #expect(movie.codec == (codec == .hevc ? .hevc : .h264))
        #expect(movie.audioChannels == [2], "microphone and system sound in one track")
        #expect(abs(movie.duration - 5.3) < 0.03)
        #expect(abs(movie.videoEnd - 5.3) < 0.01)
        #expect(movie.audioEnds.allSatisfy { abs($0 - 5.3) < 0.03 })
        #expect(movie.frames.first?.time == 0)
        #expect(zip(movie.frames, movie.frames.dropFirst()).allSatisfy { $0.time < $1.time })
        #expect(abs(movie.frames.count - Int(5.3 * Double(preset.framesPerSecond))) <= 2)

        guard FFprobe.isInstalled else { return }
        let report = try await FFprobe.report(recording.url)
        #expect(report.streams.map(\.codecName) == [codec == .hevc ? "hevc" : "h264", "aac"])
        #expect(report.streams.first?.codecTagString == (codec == .hevc ? "hvc1" : "avc1"))
        #expect(report.streams.first?.width == Int(size.width) && report.streams.first?.height == Int(size.height))
        #expect(abs((Double(report.format.duration) ?? 0) - 5.3) < 0.03)
        for index in report.streams.indices {
            let times = report.packets.filter { $0.streamIndex == index }.compactMap { Double($0.ptsTime ?? "") }
            #expect(times.count > 100 && zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
        }
    }

    /// Flash and beep happen together in the source. Pauses of odd lengths must not move them apart.
    @Test(arguments: [(48_000.0, 1), (44_100.0, 2)])
    func pictureAndSoundStayInSyncAcrossPauses(sampleRate: Double, channels: Int) async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.microphoneSampleRate = sampleRate
        script.microphoneChannels = channels
        // The tracks stay apart, to look at each.
        let rig = Rig(library.configuration(systemAudio: true), script: script, seams: .init(remux: passthroughRemux))
        try await rig.begin(preroll: 0.537)
        await rig.advance(4.213)
        await rig.session.pause()
        await rig.advance(2.771)
        await rig.session.resume()
        await rig.advance(5.102)
        await rig.session.pause()
        await rig.advance(1.618)
        await rig.session.resume()
        await rig.advance(6.377)
        let recording = try await rig.session.stop()

        let movie = try await Movie(recording.url)
        #expect(abs(movie.duration - 15.692) < 0.03)
        #expect(zip(movie.frames, movie.frames.dropFirst()).allSatisfy { $0.time < $1.time })
        let flashes = movie.flashes
        #expect(flashes.count >= 14)
        for track in 0..<2 {
            let beeps = movie.beeps(track: track)
            let offsets = flashes.compactMap { flash in beeps.map { $0 - flash }.min { abs($0) < abs($1) } }
            let worst = offsets.map(abs).max() ?? .infinity
            print(
                "A/V offset, track \(track), \(Int(sampleRate)) Hz: worst \(worst * 1000) ms over \(offsets.count) beats"
            )
            #expect(worst < 0.010)
        }
    }

    /// A teacher may drag a very small region.
    @Test(arguments: VideoCodec.allCases) func tinyTargetsCanBeRecorded(codec: VideoCodec) async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.screenSize = CGSize(width: 24, height: 10)
        let rig = Rig(library.configuration(codec: codec), script: script)
        try await rig.begin()
        await rig.advance(1)
        let movie = try await Movie(try await rig.session.stop().url)
        #expect(movie.size == script.screenSize)
        #expect(abs(movie.videoEnd - 1) < 0.01)
    }

    @Test func stillScreenIsRecordedToTheEnd() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        // One picture before the countdown ends, then nothing at all.
        script.stillScreen = [0.02..<1000]
        let rig = Rig(library.configuration(microphone: false), script: script)
        try await rig.begin(preroll: 3)
        await rig.advance(7.4)
        await rig.session.pause()
        await rig.advance(5)
        await rig.session.resume()
        await rig.advance(3.2)
        let recording = try await rig.session.stop()
        let movie = try await Movie(recording.url)
        #expect(abs(movie.duration - 10.6) < 0.01)
        #expect(abs(movie.videoEnd - 10.6) < 0.01)
        #expect(movie.frames.count < 20)
        #expect(recording.statistics.framesDropped == 0)
    }

    @Test func resumingShowsTheCurrentScreenAndPausesStayPrivate() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.stillScreen = [0..<1000]
        let rig = Rig(library.configuration(microphone: false), script: script)
        try await rig.session.prepare()
        await rig.sendFrame(luma: 40)
        await rig.advance(0.5)
        try await rig.session.beginWriting()
        await rig.advance(2)
        await rig.session.pause()
        await rig.advance(1)
        await rig.sendFrame(luma: 220)  // private
        await rig.advance(1)
        await rig.sendFrame(luma: 120)  // on screen when resuming
        await rig.advance(1)
        await rig.session.resume()
        await rig.advance(2)
        await rig.session.pause()
        await rig.sendFrame(luma: 220)  // private
        await rig.advance(1)
        let recording = try await rig.session.stop()

        let movie = try await Movie(recording.url)
        #expect(abs(movie.duration - 4) < 0.01)
        #expect(abs((movie.luma(at: 1.9) ?? 0) - 40) < 4)
        #expect(abs((movie.luma(at: 2.01) ?? 0) - 120) < 4)
        #expect(abs((movie.luma(at: 3.99) ?? 0) - 120) < 4)
        #expect(movie.frames.allSatisfy { $0.luma < 130 })
    }

    /// The encoder is busy from the start until after a pause begins, so the opening picture has to be written later.
    @Test(arguments: [false, true])
    func busyEncoderDoesNotLetPausesIn(catchesUpDuringPause: Bool) async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.stillScreen = [0..<1000]
        let isFree = Switch(false)
        let seams = RecordingSession.Seams(encoderAcceptsVideo: { isFree.isOn })
        let rig = Rig(library.configuration(), script: script, seams: seams)
        try await rig.session.prepare()
        await rig.sendFrame(luma: 40)
        try await rig.session.beginWriting()
        await rig.advance(0.3)
        await rig.session.pause()
        await rig.sendFrame(luma: 220)  // private
        isFree.isOn = catchesUpDuringPause
        await rig.advance(1)
        isFree.isOn = true
        let movie = try await Movie(try await rig.session.stop().url)
        #expect(abs(movie.videoEnd - 0.3) < 0.01)
        #expect(movie.frames.first?.time == 0)
        #expect(movie.frames.allSatisfy { abs($0.luma - 40) < 4 })
    }

    @Test func droppedFramesAreCountedAndTheLastOneIsMadeUpFor() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.stillScreen = [0..<1000]
        let isFree = Switch(true)
        let seams = RecordingSession.Seams(encoderAcceptsVideo: { isFree.isOn })
        let rig = Rig(library.configuration(), script: script, seams: seams)
        try await rig.session.prepare()
        await rig.sendFrame(luma: 40)
        try await rig.session.beginWriting()
        await rig.advance(1)
        isFree.isOn = false
        for luma: UInt8 in [80, 100, 120] {
            await rig.sendFrame(luma: luma)
            await rig.advance(0.1)
        }
        isFree.isOn = true
        await rig.advance(1)
        let recording = try await rig.session.stop()
        #expect(recording.statistics.framesDropped == 3)
        let movie = try await Movie(recording.url)
        #expect(abs(movie.videoEnd - 2.3) < 0.01)
        #expect(zip(movie.frames, movie.frames.dropFirst()).allSatisfy { $0.time < $1.time })
        // Written later, but shown from the moment it was on screen.
        #expect(abs((movie.luma(at: 1.15) ?? 0) - 40) < 4)
        #expect(abs((movie.luma(at: 1.25) ?? 0) - 120) < 4)
        #expect(movie.frames.allSatisfy { abs($0.luma - 40) < 4 || abs($0.luma - 120) < 4 })
    }

    /// Sound arrives 150 ms after it was made; what was said right before `stop()` still belongs in the file.
    @Test func stoppingWaitsForSoundOnItsWay() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.beatInterval = 1000
        script.beatLength = 1000  // sound all the time
        let source = LateSource(SyntheticCaptureSource(script: script), by: .milliseconds(150))
        let session = RecordingSession(configuration: library.configuration(), source: source)
        try await session.prepare()
        try await Task.sleep(for: .milliseconds(500))
        try await session.beginWriting()
        try await Task.sleep(for: .seconds(1.5))
        let recording = try await session.stop()
        let movie = try await Movie(recording.url)
        let last = movie.sound[0].lastIndex { abs($0) > 0.2 } ?? 0
        #expect(abs(Double(last) / 48_000 - recording.duration) < 0.03)
    }

    @Test func strangeTimestampsAreHandled() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.stillScreen = [0..<1000]
        let rig = Rig(library.configuration(microphone: false), script: script)
        try await rig.session.prepare()
        await rig.sendFrame(luma: 40)
        try await rig.session.beginWriting()
        await rig.advance(1)
        let time = rig.source.now()
        await rig.sendFrame(luma: 80, at: time)
        await rig.sendFrame(luma: 100, at: time)  // same time: shown right after
        await rig.sendFrame(luma: 200, at: time - CMTime(value: 1, timescale: 2))  // late and outdated: ignored
        await rig.sendFrame(luma: 200, at: .invalid)
        await rig.session.pause()
        await rig.session.resume()
        await rig.sendFrame(luma: 120, at: time)
        await rig.advance(1)
        let movie = try await Movie(try await rig.session.stop().url)
        #expect(abs(movie.duration - 2) < 0.01)
        #expect(zip(movie.frames, movie.frames.dropFirst()).allSatisfy { $0.time < $1.time })
        #expect(abs((movie.luma(at: 1.1) ?? 0) - 120) < 4)
        #expect(movie.frames.allSatisfy { $0.luma < 130 })
    }

    @Test func startsAtTheFirstFrameWhenNoneCameBefore() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.stillScreen = [0..<1.5]
        let rig = Rig(library.configuration(), script: script)
        try await rig.begin(preroll: 0.5)
        await rig.advance(4)
        let recording = try await rig.session.stop()
        #expect(abs(recording.duration - 3) < 0.04)
        let movie = try await Movie(recording.url)
        #expect(movie.frames.first?.time == 0)
        // Sound from before the first frame is gone, so the beat at 2 s is now at 0.5 s.
        #expect(abs((movie.beeps(track: 0).first ?? 0) - 0.5) < 0.01)
    }

    @Test func realTimeRecordingKeepsTheLastWords() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.beatInterval = 1000
        script.beatLength = 1000  // sound all the time
        let session = RecordingSession(
            configuration: library.configuration(),
            source: SyntheticCaptureSource(script: script)
        )
        let events = Task {
            var all: [RecordingEvent] = []
            for await event in session.events { all.append(event) }
            return all
        }
        try await session.prepare()
        try await Task.sleep(for: .milliseconds(300))
        try await session.beginWriting()
        try await Task.sleep(for: .seconds(2))
        let recording = try await session.stop()
        let movie = try await Movie(recording.url)
        #expect(abs(recording.duration - 2) < 0.3)
        let last = movie.sound[0].lastIndex { abs($0) > 0.2 } ?? 0
        #expect(abs(Double(last) / 48_000 - recording.duration) < 0.03)

        let all = await events.value
        #expect(all.last == .stopped(nil))
        let peaks = all.compactMap { if case .level(let level) = $0 { level.peak } else { nil } }
        #expect(peaks.count > 15 && peaks.allSatisfy { abs($0 - 0.5) < 0.01 })
        let durations = all.compactMap { if case .duration(let duration) = $0 { duration } else { nil } }
        #expect(durations.count >= 4 && durations == durations.sorted())
    }
}

@Suite(.serialized) struct LifecycleTests {
    @Test func stoppingTwiceGivesTheSameFile() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        try await rig.begin()
        await rig.advance(1)
        async let first = rig.session.stop()
        async let second = rig.session.stop()
        let results = try await [first, second, rig.session.stop()]
        #expect(Set(results.map(\.url)).count == 1)
        await rig.session.cancel()  // too late, the file stays
        #expect(library.files.count == 1)
    }

    @Test func stoppingWhilePausedEndsAtThePause() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        try await rig.begin()
        await rig.advance(2.5)
        await rig.session.pause()
        await rig.session.pause()
        await rig.advance(3)
        let recording = try await rig.session.stop()
        let movie = try await Movie(recording.url)
        #expect(abs(movie.duration - 2.5) < 0.03)
        #expect(abs(movie.videoEnd - 2.5) < 0.01)
    }

    @Test func stoppingImmediatelyStillMakesAFile() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        try await rig.begin()
        let recording = try await rig.session.stop()
        #expect(try await Movie(recording.url).frames.count == 1)
    }

    @Test func stoppingBeforeAnyFrameLeavesNothing() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.stillScreen = [0..<1000]
        let rig = Rig(library.configuration(), script: script)
        let events = rig.collectEvents()
        try await rig.begin()
        await rig.advance(1)
        await #expect(throws: RecordingError.nothingRecorded) { try await rig.session.stop() }
        await #expect(throws: RecordingError.nothingRecorded) { try await rig.session.stop() }
        #expect(await events.value.last == .stopped(.nothingRecorded))
        #expect(library.files.isEmpty && library.inProgress.isEmpty)
    }

    @Test func stoppingDuringTheCountdownLeavesNothing() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        try await rig.session.prepare()
        await rig.advance(1)
        await #expect(throws: RecordingError.nothingRecorded) { try await rig.session.stop() }
        await #expect(throws: RecordingError.nothingRecorded) { try await rig.session.beginWriting() }
        #expect(library.files.isEmpty && library.inProgress.isEmpty)
    }

    @Test func cancellingDeletesTheFile() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        let events = rig.collectEvents()
        try await rig.begin()
        await rig.advance(3)
        #expect(library.inProgress.count == 1)
        await rig.session.cancel()
        #expect(library.files.isEmpty && library.inProgress.isEmpty)
        await #expect(throws: RecordingError.cancelled) { try await rig.session.stop() }
        #expect(!(await events.value).contains { if case .stopped = $0 { true } else { false } })
    }

    @Test func callsOutOfOrderAreRejected() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        await rig.session.pause()
        await rig.session.resume()
        await #expect(throws: RecordingError.invalidState) { try await rig.session.beginWriting() }
        try await rig.session.prepare()
        await #expect(throws: RecordingError.invalidState) { try await rig.session.prepare() }
        await rig.session.cancel()
    }

    @Test func unusableFolderIsReportedBeforeTheCountdown() async throws {
        let library = try TemporaryLibrary()
        let file = library.url.appending(path: "file")
        try Data().write(to: file)
        var configuration = library.configuration()
        configuration.outputFolder = file
        let rig = Rig(configuration)
        await #expect(throws: RecordingError.folderNotWritable) { try await rig.session.prepare() }
    }

    @Test func captureErrorFinalizesTheFile() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.failure = 4
        let rig = Rig(library.configuration(), script: script)
        let events = rig.collectEvents()
        try await rig.begin(preroll: 1)
        await rig.advance(3)
        let error = RecordingError.captureStopped("synthetic failure")
        #expect(await events.value.last == .stopped(error))
        let recording = try await rig.session.stop()
        #expect(abs(try await Movie(recording.url).duration - 3) < 0.15)
        #expect(library.inProgress.isEmpty)
    }

    /// Converting a long recording takes a while, in which nobody should believe that it still goes on.
    @Test func theEndIsReportedBeforeTheFileIsReady() async throws {
        let library = try TemporaryLibrary()
        let mayEnd = Switch(false)
        let seams = RecordingSession.Seams(remux: { _, _ in
            while !mayEnd.isOn { try await Task.sleep(for: .milliseconds(10)) }
            throw CocoaError(.fileWriteUnknown)
        })
        let rig = Rig(library.configuration(), seams: seams)
        try await rig.begin()
        await rig.advance(2)
        let error = RecordingError.captureStopped("unplugged")
        rig.source.fail(with: error)
        var ends: [RecordingEvent] = []
        for await event in rig.session.events {
            switch event {
            case .finishing:
                #expect(library.files.isEmpty)
                mayEnd.isOn = true
                ends.append(event)
            case .stopped: ends.append(event)
            case .level, .duration, .warning, .window: break
            }
        }
        #expect(ends == [.finishing(error), .stopped(error)])
        #expect(library.files.count == 1)
    }

    @Test func captureErrorDuringTheCountdownEndsTheSession() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        let events = rig.collectEvents()
        try await rig.session.prepare()
        rig.source.fail(with: .captureStoppedByUser)
        #expect(await events.value == [.stopped(.captureStoppedByUser)])
        await #expect(throws: RecordingError.captureStoppedByUser) { try await rig.session.beginWriting() }
    }

    @Test(arguments: [true, false]) func lostMicrophoneIsReplaced(isReported: Bool) async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.microphoneLoss = 3.5
        script.reportsMicrophoneLoss = isReported
        let rig = Rig(library.configuration(), script: script)
        let events = rig.collectEvents()
        try await rig.begin()
        await rig.advance(12)
        let movie = try await Movie(try await rig.session.stop().url)
        #expect(await events.value.warnings == [.microphoneLost(switchedToDefault: true)])
        #expect(abs(movie.duration - 12) < 0.03 && abs(movie.audioEnds[0] - 12) < 0.03)
        // Whatever beeps are there are where they belong.
        let beeps = movie.beeps(track: 0)
        #expect(beeps.allSatisfy { abs(($0 - 0.5) - ($0 - 0.5).rounded()) < 0.01 })
        #expect(beeps.count >= (isReported ? 11 : 8))
        #expect(beeps.contains { $0 > 11 })
    }

    @Test func recordingGoesOnWithoutAnyMicrophone() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.microphoneLoss = 2
        script.hasDefaultMicrophone = false
        let rig = Rig(library.configuration(), script: script)
        let events = rig.collectEvents()
        try await rig.begin()
        await rig.advance(14)
        let movie = try await Movie(try await rig.session.stop().url)
        #expect(await events.value.warnings == [.microphoneLost(switchedToDefault: false), .microphoneSilent])
        #expect(abs(movie.audioEnds[0] - 14) < 0.03 && abs(movie.videoEnd - 14) < 0.01)
    }

    @Test func silenceIsReportedOnceAfterTenSeconds() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.silentMicrophone = [1.5..<11, 12..<25]
        let rig = Rig(library.configuration(), script: script)
        let events = rig.collectEvents()
        try await rig.begin(preroll: 1)
        await rig.advance(20)  // the first silence is too short
        #expect(await rig.session.statistics.framesWritten > 0)
        await rig.advance(7)
        _ = try await rig.session.stop()
        let all = await events.value
        #expect(all.warnings == [.microphoneSilent, .microphoneSignalReturned])
        let warning = try #require(all.firstIndex(of: .warning(.microphoneSilent)))
        let time = all[..<warning].reversed().compactMap {
            if case .duration(let duration) = $0 { duration } else { nil }
        }.first
        #expect(abs((time ?? 0) - 21) < 0.5)
    }

    @Test func failedConversionKeepsTheMovie() async throws {
        let library = try TemporaryLibrary()
        let seams = RecordingSession.Seams(remux: { _, output in
            try Data("half a file".utf8).write(to: output)
            throw CocoaError(.fileWriteOutOfSpace)
        })
        let rig = Rig(library.configuration(), seams: seams)
        try await rig.begin()
        await rig.advance(2)
        let recording = try await rig.session.stop()
        #expect(recording.url.pathExtension == "mov")
        #expect(library.files.count == 1 && library.inProgress.isEmpty)
        #expect(abs(try await Movie(recording.url).duration - 2) < 0.03)
    }

    /// A conversion that hangs, even when told to stop, must not keep the recording from the teacher.
    @Test func endlessConversionIsGivenUp() async throws {
        let library = try TemporaryLibrary()
        let mayEnd = Switch(false)
        let seams = RecordingSession.Seams(
            remux: { _, output in
                try Data("half a file".utf8).write(to: output)
                await Task.detached {
                    while !mayEnd.isOn { try? await Task.sleep(for: .milliseconds(10)) }
                }.value
                try Data("too late".utf8).write(to: output)
            },
            finishingLimit: { _, _ in .seconds(2) }
        )
        let rig = Rig(library.configuration(), seams: seams)
        try await rig.begin()
        await rig.advance(3)
        let start = ContinuousClock.now
        let recording = try await rig.session.stop()
        #expect(ContinuousClock.now - start < .seconds(10))
        #expect(recording.url.pathExtension == "mov")
        #expect(library.inProgress.isEmpty && library.locks.isEmpty)
        let movie = try await Movie(recording.url)
        #expect(abs(movie.videoEnd - 3) < 0.01 && abs(movie.audioEnds[0] - 3) < 0.03)

        mayEnd.isOn = true
        try await Task.sleep(for: .milliseconds(500))
        #expect(library.files == [recording.url.lastPathComponent] && library.inProgress.isEmpty)
    }

    /// Out of time before the movie itself is complete: it is handed over, and completed where it is now.
    @Test func movieIsHandedOverWhileItIsFinished() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration(), seams: .init(finishingLimit: { _, _ in .zero }))
        try await rig.begin()
        await rig.advance(6)
        let recording = try await rig.session.stop()
        #expect(recording.url.pathExtension == "mov" && library.inProgress.isEmpty)
        var duration = 0.0
        for _ in 0..<500 where abs(duration - 6) > 0.03 {
            try await Task.sleep(for: .milliseconds(20))
            duration = (try? await AVURLAsset(url: recording.url).load(.duration).seconds) ?? 0
        }
        let movie = try await Movie(recording.url)
        #expect(abs(movie.videoEnd - 6) < 0.05 && abs(movie.audioEnds[0] - 6) < 0.05)
        #expect(library.files == [recording.url.lastPathComponent] && library.inProgress.isEmpty)
    }

    @Test func existingFilesAreNeverReplaced() async throws {
        let library = try TemporaryLibrary()
        var urls: Set<URL> = []
        for _ in 0..<3 {
            let rig = Rig(library.configuration(microphone: false))
            try await rig.begin()
            await rig.advance(0.5)
            urls.insert(try await rig.session.stop().url)
        }
        #expect(urls.count == 3 && library.files.count == 3)
    }

    @Test func visibleWindowsCanChangeWhileRecording() async throws {
        let library = try TemporaryLibrary()
        var configuration = library.configuration()
        configuration.visibleWindowIDs = [1]
        let rig = Rig(configuration)
        try await rig.begin()
        #expect(rig.source.visibleWindowIDs == [1])
        try await rig.session.updateVisibleWindows([1, 2])
        #expect(rig.source.visibleWindowIDs == [1, 2])
        await rig.session.cancel()
    }
}

@Suite(.serialized) struct RecoveryTests {
    /// Records in another process, kills it without warning and recovers the file.
    @Test(arguments: [false, true]) func killedRecordingIsRecovered(isStill: Bool) async throws {
        let library = try TemporaryLibrary()
        let probe = Bundle(for: TemporaryLibrary.self).bundleURL.deletingLastPathComponent()
            .appending(path: "CaptureKitProbe")
        let child = try Child(probe, ["crash", library.url.path] + (isStill ? ["still"] : []))
        let greeting = await child.firstOutput(within: .seconds(30))
        let start = ContinuousClock.now
        guard greeting == Data("recording\n".utf8) else {
            await child.killIfRunning()
            Issue.record("The other process did not start recording")
            return
        }

        // While the other process records, its file is not offered and cannot be taken or deleted.
        try await Task.sleep(for: .seconds(5))
        let running = try #require(library.inProgress.first)
        let movieInProgress = RecordingFiles.inProgressFolder(in: library.url).appending(path: running)
        let taken = InterruptedRecording(url: movieInProgress, name: "taken", startedAt: Date(), duration: 1)
        #expect(await RecordingRecovery.interruptedRecordings(in: library.url).isEmpty)
        await #expect(throws: RecordingError.notRecoverable) {
            try await RecordingRecovery.recover(taken, into: library.url)
        }
        #expect(throws: RecordingError.invalidState) { try RecordingRecovery.discard(taken) }
        #expect(library.files.isEmpty && library.inProgress == [running])

        try await Task.sleep(until: start + .seconds(9.3))
        kill(child.processIdentifier, SIGKILL)
        let recorded = (ContinuousClock.now - start) / .seconds(1)
        #expect(await child.exit(within: .seconds(20)) == -SIGKILL)

        let found = await RecordingRecovery.interruptedRecordings(in: library.url)
        let interrupted = try #require(found.first)
        #expect(found.count == 1 && interrupted.name.hasSuffix("crash"))
        let recording = try await RecordingRecovery.recover(interrupted, into: library.url)
        let movie = try await Movie(recording.url)
        print("Killed after \(recorded) s, recovered \(movie.duration) s")
        #expect(recording.url.pathExtension == "mp4")
        #expect(movie.duration > recorded - 3 && movie.duration < recorded + 0.5)
        #expect(movie.videoEnd > recorded - 3 && movie.audioEnds.allSatisfy { $0 > recorded - 3 })
        #expect(zip(movie.frames, movie.frames.dropFirst()).allSatisfy { $0.time < $1.time })
        #expect(library.inProgress.isEmpty && library.locks.isEmpty)
        #expect(await RecordingRecovery.interruptedRecordings(in: library.url).isEmpty)
        if isStill { return }
        let beeps = movie.beeps(track: 0)
        let offsets = movie.flashes.dropLast().compactMap { flash in beeps.map { abs($0 - flash) }.min() }
        #expect(offsets.count >= 4 && offsets.allSatisfy { $0 < 0.02 })
    }

    /// Other processes must also keep away while the file is being converted.
    @Test func theFileStaysLockedUntilItIsSaved() async throws {
        let library = try TemporaryLibrary()
        let isConverting = Switch(false)
        let mayFinish = Switch(false)
        let seams = RecordingSession.Seams(remux: { movie, output in
            isConverting.isOn = true
            while !mayFinish.isOn { try await Task.sleep(for: .milliseconds(10)) }
            try await passthroughRemux(movie, to: output)
        })
        let rig = Rig(library.configuration(), seams: seams)
        try await rig.begin()
        await rig.advance(1)
        let name = try #require(library.inProgress.first)
        let path = InProgressClaim.lockPath(RecordingFiles.inProgressFolder(in: library.url).appending(path: name))
        // Opened separately, so it conflicts like a lock of another process.
        let file = open(path, O_RDONLY)
        defer { close(file) }
        #expect(file >= 0 && flock(file, LOCK_EX | LOCK_NB) != 0)
        let stopping = Task { try await rig.session.stop() }
        for _ in 0..<1000 where !isConverting.isOn { try await Task.sleep(for: .milliseconds(10)) }
        #expect(isConverting.isOn && flock(file, LOCK_EX | LOCK_NB) != 0)
        mayFinish.isOn = true
        #expect(try await stopping.value.url.pathExtension == "mp4")
        #expect(flock(file, LOCK_EX | LOCK_NB) == 0)
        #expect(library.locks.isEmpty)
    }

    @Test func abandonedConversionsAreRemovedAtLaunch() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        try await rig.begin()
        await rig.advance(2)
        let running = try #require(library.inProgress.first)
        let folder = RecordingFiles.inProgressFolder(in: library.url)
        func add(_ name: String) throws -> String {
            try Data("part".utf8).write(to: folder.appending(path: name))
            return name
        }
        // Belongs to the recording that is running.
        let claimed = try add((running as NSString).deletingPathExtension + ".0123ABCD.remux.mp4")
        let recoverable = try add("Interrupted.mov")
        let others = [try add("Interrupted.mp4"), try add("Interrupted.remux.mp4"), try add("A.notahexa.remux.mp4")]
        _ = try add("Interrupted.0123ABCD.remux.mp4")
        _ = try add("Published already 2.89ABCDEF.remux.mp4")

        #expect(await RecordingRecovery.removeLeftovers(in: library.url) == 2)
        #expect(Set(library.inProgress) == Set([running, claimed, recoverable] + others))
        #expect(library.locks.count == 1)
        _ = try await rig.session.stop()
        #expect(await RecordingRecovery.removeLeftovers(in: library.url) == 0)
        #expect(await RecordingRecovery.removeLeftovers(in: library.url.appending(path: "gone")) == 0)
    }

    @Test func runningRecordingsAndJunkAreLeftAlone() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        try await rig.begin()
        await rig.advance(6)
        let junk = RecordingFiles.inProgressFolder(in: library.url).appending(path: "junk.mov")
        try Data("not a movie".utf8).write(to: junk)
        #expect(await RecordingRecovery.interruptedRecordings(in: library.url).isEmpty)
        let recording = try await rig.session.stop()
        #expect(abs(recording.duration - 6) < 0.01)
        #expect(FileManager.default.fileExists(atPath: junk.path))
        let interrupted = InterruptedRecording(url: junk, name: "junk", startedAt: Date(), duration: 1)
        await #expect(throws: RecordingError.notRecoverable) {
            try await RecordingRecovery.recover(interrupted, into: library.url)
        }
        try RecordingRecovery.discard(interrupted)
        #expect(library.inProgress.isEmpty)
    }
}
