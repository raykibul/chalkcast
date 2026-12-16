import AVFoundation
import Accelerate

/// Decides where a buffer goes in a gapless audio track. Writing the track without holes is what keeps it in sync: the
/// position of a sample in the file is then its time, whatever pauses, lost devices or clock drift did to the source.
struct AudioPlacer {
    struct Placement: Equatable {
        /// Silent frames to write before the buffer.
        var silence = 0
        /// Frames to leave out at the start of the buffer.
        var skip = 0
        /// Write the buffer's last frame twice.
        var repeatsLastFrame = false
    }

    /// Beyond this the source has a real gap or overlap.
    private static let jump: Int64 = 1920  // 40 ms
    /// Below this timestamps are only jittering.
    private static let jitter: Int64 = 96  // 2 ms

    /// Frames in the track so far.
    private(set) var position: Int64 = 0
    private var segment: Int?

    /// `target` is the frame the buffer's timestamp asks for. Moves `position` past the buffer.
    mutating func place(at target: Int64, count: Int, segment: Int) -> Placement {
        var placement = Placement()
        let error = target - position
        if segment != self.segment || abs(error) > Self.jump {
            placement.silence = Int(max(0, error))
            placement.skip = Int(min(Int64(count), max(0, -error)))
        } else if error > Self.jitter {
            // The device's clock is slightly slow or fast: correct one frame per buffer, which cannot be heard.
            placement.repeatsLastFrame = true
        } else if error < -Self.jitter {
            placement.skip = min(1, count)
        }
        self.segment = segment
        position += Int64(placement.silence + count - placement.skip + (placement.repeatsLastFrame ? 1 : 0))
        return placement
    }

    /// Returns how many silent frames to write to reach `target`.
    mutating func fill(to target: Int64) -> Int {
        let count = max(0, target - position)
        position += count
        return Int(count)
    }
}

/// Turns buffers of any sample rate, format and channel count into interleaved 48 kHz Float32.
final class AudioNormalizer {
    static let sampleRate = 48_000.0

    let channels: Int
    private var converter: AVAudioConverter?

    init(channels: Int) { self.channels = channels }

    func convert(_ sample: CMSampleBuffer) -> [Float]? {
        guard let description = sample.formatDescription, let input = Self.pcmBuffer(sample, description) else {
            return nil
        }
        guard let output = resample(input), let data = output.floatChannelData else { return nil }
        let count = Int(output.frameLength)
        let sourceChannels = Int(output.format.channelCount)
        var result = [Float](repeating: 0, count: count * channels)
        if sourceChannels >= channels && channels > 1 || sourceChannels == 1 {
            for channel in 0..<channels {
                let source = data[min(channel, sourceChannels - 1)]
                for frame in 0..<count { result[frame * channels + channel] = source[frame] }
            }
        } else {
            let gain = 1 / Float(sourceChannels)
            for channel in 0..<sourceChannels {
                for frame in 0..<count { result[frame] += data[channel][frame] * gain }
            }
        }
        return result
    }

    private static func pcmBuffer(_ sample: CMSampleBuffer, _ description: CMFormatDescription) -> AVAudioPCMBuffer? {
        guard var stream = description.audioStreamBasicDescription, stream.mFormatID == kAudioFormatLinearPCM else {
            return nil
        }
        let format: AVAudioFormat?
        if stream.mChannelsPerFrame > 2 {
            let tag = kAudioChannelLayoutTag_DiscreteInOrder | stream.mChannelsPerFrame
            format = AVAudioChannelLayout(layoutTag: tag).flatMap {
                AVAudioFormat(streamDescription: &stream, channelLayout: $0)
            }
        } else {
            format = AVAudioFormat(streamDescription: &stream)
        }
        let frames = AVAudioFrameCount(sample.numSamples)
        guard let format, frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            return nil
        }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample,
            at: 0,
            frameCount: Int32(frames),
            into: buffer.mutableAudioBufferList
        )
        return status == noErr ? buffer : nil
    }

    private func resample(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter?.inputFormat != input.format {
            let output: AVAudioFormat?
            if let layout = input.format.channelLayout {
                output = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: Self.sampleRate,
                    interleaved: false,
                    channelLayout: layout
                )
            } else {
                output = AVAudioFormat(
                    standardFormatWithSampleRate: Self.sampleRate,
                    channels: input.format.channelCount
                )
            }
            converter = output.flatMap { AVAudioConverter(from: input.format, to: $0) }
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        if converter.outputFormat == input.format { return input }
        let ratio = Self.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            return nil
        }
        // Safe: the converter calls the block before `convert` returns, on this thread.
        nonisolated(unsafe) var next: AVAudioPCMBuffer? = input
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            defer { next = nil }
            inputStatus.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        return status == .error ? nil : output
    }
}

extension AudioLevel {
    init(samples: [Float]) {
        self.init(rms: vDSP.rootMeanSquare(samples), peak: vDSP.maximumMagnitude(samples))
    }
}

/// One audio track of the file: takes source buffers, hands out gapless ones.
final class AudioTrack {
    private let normalizer: AudioNormalizer
    private let format: CMAudioFormatDescription
    private var placer = AudioPlacer()

    /// Time in the file up to which the track is written.
    var end: CMTime { CMTime(value: placer.position, timescale: CMTimeScale(AudioNormalizer.sampleRate)) }

    init(channels: Int) throws {
        normalizer = AudioNormalizer(channels: channels)
        let bytes = UInt32(channels * MemoryLayout<Float>.size)
        format = try CMAudioFormatDescription(
            audioStreamBasicDescription: AudioStreamBasicDescription(
                mSampleRate: AudioNormalizer.sampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
                mBytesPerPacket: bytes,
                mFramesPerPacket: 1,
                mBytesPerFrame: bytes,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 32,
                mReserved: 0
            )
        )
    }

    func normalize(_ sample: CMSampleBuffer) -> [Float]? { normalizer.convert(sample) }

    /// Cuts `samples`, which start at source time `start`, to the recorded stretches and places them in the track.
    func place(_ samples: [Float], at start: CMTime, on timeline: RecordingTimeline) -> [CMSampleBuffer] {
        let channels = normalizer.channels
        let frames = samples.count / channels
        let end = start + CMTime(value: Int64(frames), timescale: CMTimeScale(AudioNormalizer.sampleRate))
        var buffers: [CMSampleBuffer] = []
        for piece in timeline.pieces(from: start, to: end) {
            let first = min(frames, Self.frame(piece.sourceStart - start))
            let last = min(frames, Self.frame(piece.sourceEnd - start))
            guard first < last else { continue }
            var position = placer.position
            let placement = placer.place(
                at: Int64(Self.frame(piece.fileStart)),
                count: last - first,
                segment: piece.segment
            )
            buffers += silence(frames: placement.silence, at: &position)
            var part = Array(samples[(first + placement.skip) * channels..<last * channels])
            if placement.repeatsLastFrame { part += part.suffix(channels) }
            buffers += [makeBuffer(part, at: &position)].compactMap { $0 }
        }
        return buffers
    }

    /// Silence up to `time` in the file.
    func fill(to time: CMTime) -> [CMSampleBuffer] {
        var position = placer.position
        return silence(frames: placer.fill(to: Int64(Self.frame(time))), at: &position)
    }

    private static func frame(_ time: CMTime) -> Int {
        Int(CMTimeConvertScale(time, timescale: CMTimeScale(AudioNormalizer.sampleRate), method: .default).value)
    }

    private func silence(frames: Int, at position: inout Int64) -> [CMSampleBuffer] {
        var buffers: [CMSampleBuffer] = []
        var remaining = frames
        while remaining > 0 {
            let count = min(remaining, 4800)
            let zeros = [Float](repeating: 0, count: count * normalizer.channels)
            if let buffer = makeBuffer(zeros, at: &position) { buffers.append(buffer) }
            remaining -= count
        }
        return buffers
    }

    private func makeBuffer(_ samples: [Float], at position: inout Int64) -> CMSampleBuffer? {
        guard !samples.isEmpty else { return nil }
        let frames = samples.count / normalizer.channels
        let time = CMTime(value: position, timescale: CMTimeScale(AudioNormalizer.sampleRate))
        position += Int64(frames)
        return CMSampleBuffer.pcm(samples, frames: frames, format: format, at: time)
    }
}

extension CMSampleBuffer {
    /// A buffer with a copy of interleaved Float32 samples.
    static func pcm(
        _ samples: [Float],
        frames: Int,
        format: CMAudioFormatDescription,
        at time: CMTime
    ) -> CMSampleBuffer? {
        samples.withUnsafeBytes { bytes in
            var block: CMBlockBuffer?
            guard
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: nil,
                    memoryBlock: nil,
                    blockLength: bytes.count,
                    blockAllocator: nil,
                    customBlockSource: nil,
                    offsetToData: 0,
                    dataLength: bytes.count,
                    flags: kCMBlockBufferAssureMemoryNowFlag,
                    blockBufferOut: &block
                ) == noErr,
                let block, let base = bytes.baseAddress,
                CMBlockBufferReplaceDataBytes(
                    with: base,
                    blockBuffer: block,
                    offsetIntoDestination: 0,
                    dataLength: bytes.count
                ) == noErr
            else { return nil }
            var buffer: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil,
                dataBuffer: block,
                formatDescription: format,
                sampleCount: frames,
                presentationTimeStamp: time,
                packetDescriptions: nil,
                sampleBufferOut: &buffer
            )
            return buffer
        }
    }
}
