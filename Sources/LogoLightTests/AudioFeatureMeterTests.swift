import CoreAudio
import Foundation
import LogoLightCore

private final class FeatureClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0.0
    var now: Double { lock.withLock { value } }
    func advance(_ seconds: Double) { lock.withLock { value += seconds } }
}

/// Allocates synthetic PCM only for the duration of add(); never opens an audio device.
private func feedFeatures(_ meter: AudioFeatureMeter, channels: [[Float]], planar: Bool = false,
                          sampleRate: Double = 48_000) {
    precondition(!channels.isEmpty && channels.allSatisfy { $0.count == channels[0].count })
    let arrays: [[Float]] = planar ? channels : [(0..<channels[0].count).flatMap { frame in channels.map { $0[frame] } }]
    let byteCount = MemoryLayout<AudioBufferList>.size + (arrays.count - 1) * MemoryLayout<AudioBuffer>.stride
    let storage = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: MemoryLayout<AudioBufferList>.alignment)
    let pointer = storage.bindMemory(to: AudioBufferList.self, capacity: 1)
    pointer.initialize(to: AudioBufferList())
    pointer.pointee.mNumberBuffers = UInt32(arrays.count)
    let list = UnsafeMutableAudioBufferListPointer(pointer)
    var allocations: [UnsafeMutablePointer<Float>] = []
    defer {
        allocations.forEach { $0.deallocate() }
        pointer.deinitialize(count: 1)
        storage.deallocate()
    }
    for (index, array) in arrays.enumerated() {
        let data = UnsafeMutablePointer<Float>.allocate(capacity: max(1, array.count))
        array.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { data.initialize(from: base, count: array.count) }
        }
        allocations.append(data)
        list[index] = AudioBuffer(mNumberChannels: UInt32(planar ? 1 : channels.count),
                                  mDataByteSize: UInt32(array.count * MemoryLayout<Float>.size), mData: data)
    }
    meter.add(UnsafePointer(list.unsafeMutablePointer), sampleRate: sampleRate)
}

private func featureTone(_ frequency: Double, amplitude: Double = 0.2, start: Int = 0,
                         frames: Int = 480) -> [Float] {
    (start..<(start + frames)).map { Float(amplitude * sin(2 * Double.pi * frequency * Double($0) / 48_000)) }
}

@MainActor
func audioFeatureMeterTests(_ t: TestHarness) {
    print("\nAudio features: synthetic buffers only")
    let silence = MusicSample(loudness: 0, bassLoudness: 0, audible: false)

    t.test("raw silence gate is independent of the normalized loudness envelope") {
        let meter = AudioFeatureMeter(clock: { 0 })
        feedFeatures(meter, channels: [featureTone(80)])
        t.expect(meter.sample.audible)
        t.expect(meter.sample.loudness > 0.9)
        feedFeatures(meter, channels: [Array(repeating: 0, count: 480)])
        t.expect(!meter.sample.audible)
        t.expect(meter.sample.loudness > 0, "the released envelope may remain visible while raw input is silent")
        let quietMeter = AudioFeatureMeter(clock: { 0 })
        feedFeatures(quietMeter, channels: [featureTone(80, amplitude: 0.0005)])
        t.expect(!quietMeter.sample.audible)
        t.expectEqual(quietMeter.sample.loudness, 0)
    }
    t.test("opposite-phase stereo retains full energy and bass without channel cancellation") {
        let mono = AudioFeatureMeter(clock: { 0 }), stereo = AudioFeatureMeter(clock: { 0 })
        let tone = featureTone(80)
        feedFeatures(mono, channels: [tone])
        feedFeatures(stereo, channels: [tone, tone.map { -$0 }])
        t.expect(stereo.sample.audible)
        t.expect(abs(stereo.sample.loudness - mono.sample.loudness) < 1e-12)
        t.expect(abs(stereo.sample.bassLoudness - mono.sample.bassLoudness) < 1e-12)
    }
    t.test("bass stays frequency-sensitive after prolonged steady tones") {
        let low = AudioFeatureMeter(clock: { 0 }), high = AudioFeatureMeter(clock: { 0 })
        for index in 0..<200 {
            feedFeatures(low, channels: [featureTone(80, start: index * 480)])
            feedFeatures(high, channels: [featureTone(4_000, start: index * 480)])
        }
        t.expect(low.sample.loudness > 0.9 && high.sample.loudness > 0.99,
                 "low \(low.sample), high \(high.sample)")
        t.expect(low.sample.bassLoudness > 0.8)
        t.expect(high.sample.bassLoudness < 0.1)
    }
    t.test("nonfinite and over-range PCM cannot produce unbounded features") {
        let meter = AudioFeatureMeter(clock: { 0 })
        feedFeatures(meter, channels: [Array(repeating: [.nan, .infinity, -.infinity, Float.greatestFiniteMagnitude], count: 120).flatMap { $0 }])
        let sample = meter.sample
        t.expect(sample.loudness.isFinite && (0...1).contains(sample.loudness))
        t.expect(sample.bassLoudness.isFinite && (0...1).contains(sample.bassLoudness))
        feedFeatures(meter, channels: [Array(repeating: .nan, count: 480)])
        t.expect(!meter.sample.audible)
    }
    t.test("stale features become silence without disguising the last callback timestamp") {
        let clock = FeatureClock()
        let meter = AudioFeatureMeter(clock: { clock.now })
        t.expectEqual(meter.sample, silence)
        t.expectEqual(meter.lastSampleAt, nil)
        feedFeatures(meter, channels: [featureTone(80)])
        clock.advance(0.99)
        t.expect(meter.sample.audible)
        clock.advance(0.01)
        t.expectEqual(meter.sample, silence)
        t.expectEqual(meter.lastSampleAt, 0)
        feedFeatures(meter, channels: [featureTone(80)])
        t.expect(meter.sample.audible)
        t.expectEqual(meter.lastSampleAt, 1)
    }
    t.test("reset clears timestamp, normalization and per-channel filter history") {
        let meter = AudioFeatureMeter(clock: { 0 }), fresh = AudioFeatureMeter(clock: { 0 })
        feedFeatures(meter, channels: [featureTone(80)])
        meter.reset()
        t.expectEqual(meter.sample, silence)
        t.expectEqual(meter.lastSampleAt, nil)
        let tone = featureTone(4_000, amplitude: 0.01)
        feedFeatures(meter, channels: [tone])
        feedFeatures(fresh, channels: [tone])
        t.expectEqual(meter.sample, fresh.sample)
    }
    t.test("planar and interleaved layouts preserve independent channel filter continuity") {
        let interleaved = AudioFeatureMeter(clock: { 0 }), alternating = AudioFeatureMeter(clock: { 0 })
        for index in 0..<20 {
            let channels = [featureTone(80, start: index * 480), featureTone(4_000, start: index * 480)]
            feedFeatures(interleaved, channels: channels)
            feedFeatures(alternating, channels: channels, planar: index.isMultiple(of: 2))
        }
        t.expect(abs(interleaved.sample.loudness - alternating.sample.loudness) < 1e-12)
        t.expect(abs(interleaved.sample.bassLoudness - alternating.sample.bassLoudness) < 1e-12)
    }
    t.test("invalid sample rates and empty PCM leave previous features untouched") {
        let meter = AudioFeatureMeter(clock: { 0 })
        feedFeatures(meter, channels: [featureTone(80)])
        let previous = meter.sample
        for rate in [0.0, -1, .nan, .infinity] {
            feedFeatures(meter, channels: [Array(repeating: 0, count: 480)], sampleRate: rate)
        }
        feedFeatures(meter, channels: [[]])
        t.expectEqual(meter.sample, previous)
    }
    t.test("midrange feature distinguishes a mid tone from low and high tones") {
        let bass = AudioFeatureMeter(clock: { 0 })
        let mid = AudioFeatureMeter(clock: { 0 })
        let high = AudioFeatureMeter(clock: { 0 })
        for index in 0..<100 {
            feedFeatures(bass, channels: [featureTone(80, start: index * 480)])
            feedFeatures(mid, channels: [featureTone(1_000, start: index * 480)])
            feedFeatures(high, channels: [featureTone(12_000, start: index * 480)])
        }
        t.expect(mid.sample.midLoudness > 0.7)
        t.expect(mid.sample.midLoudness > bass.sample.midLoudness + 0.25)
        t.expect(mid.sample.midLoudness > high.sample.midLoudness + 0.4)
        mid.reset()
        t.expectEqual(mid.sample.midLoudness, 0)
    }

    t.test("small spectral changes at equal total energy reach the music response") {
        let meter = AudioFeatureMeter(clock: { 0 })
        var response = MusicResponse()
        let settings = MusicSettings(preset: .pop, strength: 1)
        func mix(_ share: Double, start: Int) -> [Float] {
            (start..<(start + 4_800)).map { index in
                let time = Double(index) / 48_000
                return Float(0.2 * (sqrt(1 - share) * sin(2 * Double.pi * 80 * time)
                                    + sqrt(share) * sin(2 * Double.pi * 1_000 * time)))
            }
        }
        var before = 0.0
        for index in 0..<50 {
            feedFeatures(meter, channels: [mix(0.4, start: index * 4_800)])
            before = response.update(sample: meter.sample, delta: 0.1, settings: settings) ?? 0
        }
        let original = meter.sample
        feedFeatures(meter, channels: [mix(0.45, start: 50 * 4_800)])
        let changed = meter.sample
        let after = response.update(sample: changed, delta: 0.1, settings: settings) ?? 0
        t.expect(abs(original.loudness - changed.loudness) < 0.01, "total energy must stay unchanged")
        t.expect(changed.midLoudness > original.midLoudness + 0.01)
        t.expect(after > before + 0.05, "small real PCM midrange change did not affect response: \(before) -> \(after)")
    }

}
