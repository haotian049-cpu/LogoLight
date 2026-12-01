import CoreAudio
import Foundation

/// Thread-safe scalar features from transient Float32 PCM buffers. No raw audio is retained.
/// A single lock also serializes reset against in-flight callbacks and protects filter history.
public final class AudioFeatureMeter: @unchecked Sendable {
    private let lock = NSLock()
    private let clock: @Sendable () -> Double
    private var meter = LoudnessMeter()
    private var midMeter: LoudnessMeter = {
        var value = LoudnessMeter(); value.range = 12; return value
    }()
    private var lowpass = [Double](repeating: 0, count: 32)
    private var upperLowpass = [Double](repeating: 0, count: 32)
    private var channelCount = 0
    private var previousSampleRate = 0.0
    private var bassLoudness = 0.0
    private var midLoudness = 0.0
    private var audible = false
    private var sampledAt: Double?

    public init(clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    public var lastSampleAt: Double? { lock.withLock { sampledAt } }

    public var sample: MusicSample {
        lock.withLock {
            let age = sampledAt.map { clock() - $0 }
            let fresh = age.map { $0.isFinite && $0 >= 0 && $0 < 1 } ?? false
            return MusicSample(loudness: fresh ? meter.loudness : 0,
                               bassLoudness: fresh ? bassLoudness : 0, audible: fresh && audible,
                               midLoudness: fresh ? midLoudness : 0)
        }
    }

    public func reset() {
        lock.withLock {
            meter = LoudnessMeter()
            midMeter = LoudnessMeter(); midMeter.range = 12
            upperLowpass = [Double](repeating: 0, count: 32)
            lowpass = [Double](repeating: 0, count: 32)
            channelCount = 0
            previousSampleRate = 0
            bassLoudness = 0
            midLoudness = 0
            audible = false
            sampledAt = nil
        }
    }

    /// Accepts interleaved or planar Float32 PCM, with equal frame counts in each buffer.
    /// At most 32 channels, 65,536 frames and 262,144 total samples per callback are supported.
    /// Invalid/oversized layouts leave the preceding sample untouched.
    public func add(_ list: UnsafePointer<AudioBufferList>, sampleRate: Double) {
        guard sampleRate.isFinite, sampleRate > 0,
              (1...32).contains(list.pointee.mNumberBuffers) else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        var channels = 0
        var frames: Int?
        for buffer in buffers {
            let count = Int(buffer.mNumberChannels)
            let bytes = Int(buffer.mDataByteSize)
            guard count > 0, count <= 32 - channels, buffer.mData != nil,
                  bytes > 0, bytes % (MemoryLayout<Float>.size * count) == 0 else { return }
            let bufferFrames = bytes / MemoryLayout<Float>.size / count
            guard bufferFrames <= 65_536, frames == nil || frames == bufferFrames else { return }
            frames = bufferFrames
            channels += count
        }
        guard let frames, channels > 0, frames * channels <= 262_144 else { return }

        lock.withLock {
            let now = clock()
            guard now.isFinite else { return }
            // Layout changes preserving channel order (planar/interleaved) retain history.
            if channels != channelCount || sampleRate != previousSampleRate {
                lowpass = [Double](repeating: 0, count: 32)
                upperLowpass = [Double](repeating: 0, count: 32)
                midMeter = LoudnessMeter(); midMeter.range = 12
                channelCount = channels
                previousSampleRate = sampleRate
            }
            let alpha = -expm1(-2 * Double.pi * 180 / sampleRate)
            let upperAlpha = -expm1(-2 * Double.pi * 4_000 / sampleRate)
            var sum = 0.0, bassSum = 0.0, midSum = 0.0, channelOffset = 0
            for buffer in buffers {
                let count = Int(buffer.mNumberChannels)
                let values = buffer.mData!.assumingMemoryBound(to: Float.self)
                for index in 0..<(frames * count) {
                    let value = values[index]
                    let x = value.isFinite ? min(max(Double(value), -1), 1) : 0
                    let channel = channelOffset + index % count
                    lowpass[channel] += alpha * (x - lowpass[channel])
                    upperLowpass[channel] += upperAlpha * (x - upperLowpass[channel])
                    let mid = upperLowpass[channel] - lowpass[channel]
                    midSum += mid * mid
                    sum += x * x
                    bassSum += lowpass[channel] * lowpass[channel]
                }
                channelOffset += count
            }
            let samples = Double(frames * channels)
            let rms = sqrt(sum / samples)
            let bassRMS = sqrt(bassSum / samples)
            meter.add(rms: rms, seconds: Double(frames) / sampleRate)
            let midRMS = sqrt(midSum / samples)
            midMeter.add(rms: midRMS, seconds: Double(frames) / sampleRate)
            midLoudness = midMeter.loudness * min(1, midRMS / max(rms, 1e-12))
            // Preserve spectral contrast: a separately normalized bass ceiling would eventually
            // make even a high-frequency tone look like full-strength bass.
            bassLoudness = meter.loudness * min(1, bassRMS / max(rms, 1e-12))
            audible = rms > 0.001
            sampledAt = now
        }
    }
}
