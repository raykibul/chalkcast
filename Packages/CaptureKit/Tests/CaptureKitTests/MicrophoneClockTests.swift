import CoreMedia
import Testing

@testable import CaptureKit

@Suite struct MicrophoneClockTests {
    /// A microphone's clock starts anywhere. The sound has to get the time at which it was really heard.
    @Test func soundIsMovedToTheClockOfTheMac() throws {
        let host = CMClockGetHostTimeClock()
        let device = try CMTimebase(sourceClock: host)
        try device.setTime(CMTime(value: 5, timescale: 1))
        try device.setRate(1)
        let stream = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        let format = try CMAudioFormatDescription(audioStreamBasicDescription: stream)
        let samples = [Float](repeating: 0.25, count: 480)
        let sample = try #require(
            CMSampleBuffer.pcm(samples, frames: 480, format: format, at: device.time)
        )
        let moved = try #require(onHostClock(sample, from: device))
        #expect(abs((moved.presentationTimeStamp - CMClockGetTime(host)).seconds) < 0.1)
        #expect(moved.numSamples == 480 && abs(moved.duration.seconds - 0.01) < 0.0001)
        #expect(try #require(moved.dataBuffer).dataBytes() == #require(sample.dataBuffer).dataBytes())
        #expect(onHostClock(sample, from: nil) === sample)
    }
}
