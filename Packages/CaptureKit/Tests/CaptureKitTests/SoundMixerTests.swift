import AVFoundation
import Testing

@testable import CaptureKit

@Suite struct SoundMixerTests {
    /// Records with both sounds and keeps the tracks apart.
    private func twoTrackMovie(in library: TemporaryLibrary, seconds: Double) async throws -> URL {
        let rig = Rig(
            library.configuration(systemAudio: true),
            seams: .init(remux: { _, _ in throw CocoaError(.fileWriteUnknown) })
        )
        try await rig.begin()
        await rig.advance(seconds)
        return try await rig.session.stop().url
    }

    /// Not mixed down to one channel, which would change how loud it is.
    private func leftChannel(_ url: URL) async throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        )
        try file.read(into: buffer)
        return Array(
            UnsafeBufferPointer(start: try #require(buffer.floatChannelData)[0], count: Int(buffer.frameLength))
        )
    }

    private func videoPackets(_ url: URL) async throws -> [(time: Double, data: Data)] {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        #expect(reader.startReading())
        var packets: [(Double, Data)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard sample.numSamples > 0, let data = sample.dataBuffer else { continue }
            packets.append((sample.presentationTimeStamp.seconds, try data.dataBytes()))
        }
        return packets
    }

    @Test func bothSoundsEndUpInOneTrackNextToTheSamePicture() async throws {
        let library = try TemporaryLibrary()
        let source = try await twoTrackMovie(in: library, seconds: 7.3)
        let before = try await Movie(source)
        #expect(before.audioChannels == [1, 2])
        let output = library.url.appending(path: "mixed.mp4")
        try await convertForSharing(source, to: output)

        let after = try await Movie(output)
        #expect(after.audioChannels == [2])
        #expect(abs(after.duration - 7.3) < 0.03 && abs(after.videoEnd - 7.3) < 0.01)
        #expect(abs(after.audioEnds[0] - 7.3) < 0.03)
        let (old, new) = try await (videoPackets(source), videoPackets(output))
        #expect(old.map(\.data) == new.map(\.data), "not encoded again")
        #expect(zip(old, new).allSatisfy { abs($0.time - $1.time) < 0.0001 })

        // The mix is the sum, at the same times.
        let count = min(before.sound[0].count, before.sound[1].count, after.sound[0].count)
        let sum = (0..<count).map { before.sound[0][$0] + before.sound[1][$0] }
        func correlation(_ shift: Int) -> Double {
            var (product, first, second) = (0.0, 0.0, 0.0)
            for index in stride(from: 1000, to: count - 1000, by: 3) {
                let (a, b) = (Double(sum[index]), Double(after.sound[0][index + shift]))
                product += a * b
                first += a * a
                second += b * b
            }
            return product / (first * second).squareRoot()
        }
        #expect(correlation(0) > 0.98, "\(correlation(0))")
        // Between the beeps nothing is limited, and voice and system sound, at 0.01 each, are as loud as before.
        let quiet = try await leftChannel(output)[33_600..<45_600].map(abs).max()!
        #expect(abs(quiet - 0.02) < 0.0015, "\(quiet)")
    }

    @Test func aFailedMixKeepsBothTracks() async throws {
        let library = try TemporaryLibrary()
        let source = try await twoTrackMovie(in: library, seconds: 2)
        let output = library.url.appending(path: "mixed.mp4")
        // Something is in the way of the mixed file only: the fallback removes it first.
        try Data("half a file".utf8).write(to: output)
        try await convertForSharing(source, to: output)
        #expect(try await Movie(output).audioChannels == [1, 2])
    }

    @Test func aMixThatIsCancelledEndsSoon() async throws {
        let library = try TemporaryLibrary()
        let source = try await twoTrackMovie(in: library, seconds: 60)
        let output = library.url.appending(path: "mixed.mp4")
        let mixing = Task { try await convertForSharing(source, to: output) }
        try await Task.sleep(for: .milliseconds(30))
        mixing.cancel()
        let start = ContinuousClock.now
        await #expect(throws: (any Error).self) { try await mixing.value }
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func recoveryMixesToo() async throws {
        let library = try TemporaryLibrary()
        let movie = try await twoTrackMovie(in: library, seconds: 3)
        let folder = RecordingFiles.inProgressFolder(in: library.url)
        try FileManager.default.moveItem(at: movie, to: folder.appending(path: "Crashed.mov"))
        let found = try #require(await RecordingRecovery.interruptedRecordings(in: library.url).first)
        let recovered = try await RecordingRecovery.recover(found, into: library.url)
        #expect(recovered.url.lastPathComponent == "Crashed.mp4")
        #expect(try await Movie(recovered.url).audioChannels == [2])
    }

    // MARK: - Limiter

    /// Runs interleaved stereo through a limiter, in blocks as the mixer does.
    private func limited(_ input: [Float]) -> [Float] {
        var samples = input
        let limiter = Limiter()
        samples.withUnsafeMutableBufferPointer { buffer in
            let blocks = Limiter.blocks(of: buffer)
            for (index, block) in blocks.enumerated() {
                limiter.apply(to: block, next: index + 1 < blocks.count ? Limiter.neededGain(blocks[index + 1]) : 1)
            }
        }
        return samples
    }

    private func tone(_ seconds: Double, _ level: (Double) -> Float) -> [Float] {
        (0..<Int(seconds * 48_000)).flatMap { frame -> [Float] in
            let time = Double(frame) / 48_000
            let value = level(time) * Float(sin(time * 2 * .pi * 440))
            return [value, value]
        }
    }

    @Test func ordinarySoundIsNotChanged() {
        let quiet = tone(1) { _ in 0.8 }
        #expect(limited(quiet) == quiet)
    }

    @Test func loudSoundIsTurnedDownInsteadOfCutOff() {
        let loud = limited(tone(2) { 0.5 < $0 && $0 < 1 ? 1.8 : 0.5 })
        #expect(loud.allSatisfy { abs($0) <= Limiter.ceiling + 0.0001 })
        // Still a sine, whose peak is the square root of two times its average; a cut-off one is flatter.
        let middle = loud[Int(0.7 * 96_000)..<Int(0.9 * 96_000)]
        let power = middle.reduce(0) { $0 + Double($1 * $1) } / Double(middle.count)
        #expect(abs(Double(middle.map(abs).max()!) / power.squareRoot() - 2.0.squareRoot()) < 0.02)
        // No clicks: the sound never jumps further than a tone of that height does.
        let steps = stride(from: 2, to: loud.count, by: 2).map { abs(loud[$0] - loud[$0 - 2]) }
        #expect(steps.max()! < 0.89 * 2 * .pi * 440 / 48_000 * 1.2)
        // And back to normal within a second.
        #expect(abs(loud.suffix(4800).map(abs).max()! - 0.5) < 0.01)
    }

    @Test func twoLoudTracksDoNotClip() async throws {
        let library = try TemporaryLibrary()
        var script = SyntheticCaptureSource.Script()
        script.beatInterval = 0.5
        script.beatAmplitude = 0.95
        let rig = Rig(library.configuration(systemAudio: true), script: script)
        try await rig.begin()
        await rig.advance(4)
        let left = try await leftChannel(try await rig.session.stop().url)
        let peak = left.map(abs).max() ?? 0
        #expect(peak > 0.8 && peak < 1, "\(peak)")
    }
}
