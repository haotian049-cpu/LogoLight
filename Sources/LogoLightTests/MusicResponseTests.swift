import Foundation
import LogoLightCore

@MainActor
func musicResponseTests(_ t: TestHarness) {
    print("\nMusic: bounded presets and silence policy (pure simulation)")
    let sound = MusicSample(loudness: 1, bassLoudness: 1, audible: true)
    let quiet = MusicSample(loudness: 0, bassLoudness: 0, audible: false)

    t.test("music settings stay finite and bounded after initialization and edits") {
        t.expectEqual(MusicSettings(), MusicSettings(preset: .pop, strength: 0.6, smoothing: 1, silenceDelay: 5))
        var settings = MusicSettings(strength: .nan, smoothing: -.infinity, silenceDelay: .infinity)
        t.expectEqual(settings, MusicSettings())
        settings.strength = 20; settings.smoothing = -1; settings.silenceDelay = 100
        t.expectEqual(settings.strength, 1)
        t.expectEqual(settings.smoothing, 0.04)
        t.expectEqual(settings.silenceDelay, 30)
        settings.strength = -1; settings.smoothing = 20; settings.silenceDelay = -10
        t.expectEqual(settings.strength, 0)
        t.expectEqual(settings.smoothing, 1)
        t.expectEqual(settings.silenceDelay, 1)
        settings.strength = .nan; settings.smoothing = .infinity; settings.silenceDelay = .nan
        t.expectEqual(settings, MusicSettings())
        t.expectEqual(MusicPreset.allCases, [.piano, .pop])
    }
    t.test("startup and resume require 60 ms of continuous audible input") {
        var response = MusicResponse()
        t.expect(response.isBreathing)
        t.expectEqual(response.update(sample: quiet, delta: 0.1, settings: .init()), nil)
        t.expectEqual(response.update(sample: sound, delta: 0.03, settings: .init()), nil)
        _ = response.update(sample: quiet, delta: 0.01, settings: .init())
        t.expectEqual(response.update(sample: sound, delta: 0.03, settings: .init()), nil)
        t.expect(response.update(sample: sound, delta: 0.03, settings: .init()) != nil)
        t.expect(!response.isBreathing)
    }
    t.test("quiet phrases reset the five-second silence debounce without mode flapping") {
        var response = MusicResponse()
        _ = response.update(sample: sound, delta: 0.12, settings: .init())
        for _ in 0..<49 { t.expect(response.update(sample: quiet, delta: 0.1, settings: .init()) != nil) }
        _ = response.update(sample: sound, delta: 0.01, settings: .init())
        for _ in 0..<49 { t.expect(response.update(sample: quiet, delta: 0.1, settings: .init()) != nil) }
        t.expectEqual(response.update(sample: quiet, delta: 0.1, settings: .init()), nil)
        t.expect(response.isBreathing)
        t.expectEqual(response.update(sample: sound, delta: 0.03, settings: .init()), nil)
        t.expect(response.update(sample: sound, delta: 0.03, settings: .init()) != nil)
    }
    t.test("configured silence duration is respected and invalid time cannot advance debounce") {
        var response = MusicResponse()
        let settings = MusicSettings(silenceDelay: 1)
        for delta in [0.0, -1, .nan, .infinity] {
            t.expectEqual(response.update(sample: sound, delta: delta, settings: settings), nil)
        }
        _ = response.update(sample: sound, delta: 0.12, settings: settings)
        for delta in [0.0, -1, .nan, .infinity] {
            t.expect(response.update(sample: quiet, delta: delta, settings: settings) != nil)
        }
        t.expect(response.update(sample: quiet, delta: 100, settings: settings) != nil)
        for _ in 0..<2 { t.expect(response.update(sample: quiet, delta: 0.25, settings: settings) != nil) }
        t.expectEqual(response.update(sample: quiet, delta: 0.25, settings: settings), nil)
    }
    t.test("Piano has lower contrast while Pop emphasizes bass") {
        func settled(_ preset: MusicPreset, _ sample: MusicSample) -> Double {
            var response = MusicResponse()
            var level = 0.0
            for _ in 0..<200 {
                level = response.update(sample: sample, delta: 0.03, settings: .init(preset: preset)) ?? 0
            }
            return level
        }
        let soft = MusicSample(loudness: 0.05, bassLoudness: 0.05, audible: true)
        t.expect(settled(.piano, sound) - settled(.piano, soft) < settled(.pop, sound) - settled(.pop, soft))
        let noBass = MusicSample(loudness: 0.4, bassLoudness: 0, audible: true)
        let bass = MusicSample(loudness: 0.4, bassLoudness: 1, audible: true)
        t.expectEqual(settled(.piano, noBass), settled(.piano, bass))
        t.expect(settled(.pop, bass) > settled(.pop, noBass) + 0.15)
    }
    t.test("strength controls range and smoothing controls attack speed") {
        func attack(strength: Double = 0.6, smoothing: Double) -> Double {
            var response = MusicResponse()
            return response.update(sample: sound, delta: 0.12,
                                   settings: .init(preset: .pop, strength: strength, smoothing: smoothing))!
        }
        t.expect(attack(smoothing: 0.04) > attack(smoothing: 1))
        t.expect(attack(strength: 1, smoothing: 0.18) > attack(strength: 0, smoothing: 0.18))
    }
    t.test("samples and output remain bounded under malformed features and preset changes") {
        t.expectEqual(MusicSample(loudness: .nan, bassLoudness: .infinity, audible: false), quiet)
        t.expectEqual(MusicSample(loudness: -2, bassLoudness: 4, audible: true),
                      MusicSample(loudness: 0, bassLoudness: 1, audible: true))
        var response = MusicResponse()
        for index in 0..<400 {
            let sample = MusicSample(loudness: index.isMultiple(of: 2) ? .nan : 100,
                                     bassLoudness: index.isMultiple(of: 3) ? -.infinity : 1,
                                     audible: true)
            if let level = response.update(sample: sample, delta: 0.03,
                                           settings: .init(preset: index.isMultiple(of: 2) ? .piano : .pop)) {
                t.expect(level.isFinite && (0...1).contains(level))
            }
        }
    }
    t.test("sustained envelopes are independent of callback subdivision") {
        var coarse = MusicResponse(), fine = MusicResponse()
        var a = 0.0, b = 0.0
        for _ in 0..<10 { a = coarse.update(sample: sound, delta: 0.12, settings: .init()) ?? 0 }
        for _ in 0..<120 { b = fine.update(sample: sound, delta: 0.01, settings: .init()) ?? 0 }
        t.expect(abs(a - b) < 1e-10)
    }
    t.test("Pop expands quiet-to-loud contrast while Piano stays gentle without adding a cycle") {
        func settled(_ preset: MusicPreset, energy: Double, bass: Double) -> Double {
            var response = MusicResponse()
            var result = 0.0
            for _ in 0..<300 {
                result = response.update(sample: MusicSample(loudness: energy, bassLoudness: bass, audible: true),
                                         delta: 0.03, settings: MusicSettings(preset: preset, strength: 1)) ?? 0
            }
            return result
        }
        let quiet = settled(.pop, energy: 0.35, bass: 0.25)
        let loud = settled(.pop, energy: 0.95, bass: 0.85)
        t.expect(quiet < 0.15)
        t.expect(loud > 0.8)
        let pianoRange = settled(.piano, energy: 0.95, bass: 0.85) - settled(.piano, energy: 0.35, bass: 0.25)
        t.expect(loud - quiet > pianoRange + 0.4)
    }

    t.test("maximum smoothing retains fast attack and a smoother release") {
        var response = MusicResponse()
        let settings = MusicSettings(preset: .pop, strength: 1)
        t.expectEqual(settings.smoothing, 1)
        let attack = response.update(sample: sound, delta: 0.12, settings: settings) ?? 0
        t.expect(attack > 0.8, "max smoothing delayed attack: \(attack)")
        let release = response.update(sample: MusicSample(loudness: 0.1, bassLoudness: 0.1, audible: true),
                                      delta: 0.03, settings: settings) ?? 0
        t.expect(release < attack && release > attack * 0.7)
    }
    t.test("small midrange changes respond even with unchanged full-band and bass energy") {
        var response = MusicResponse()
        let settings = MusicSettings(preset: .pop, strength: 1)
        let base = MusicSample(loudness: 0.65, bassLoudness: 0.1, audible: true, midLoudness: 0.4)
        var before = 0.0
        for _ in 0..<300 { before = response.update(sample: base, delta: 0.03, settings: settings) ?? 0 }
        let change = MusicSample(loudness: 0.65, bassLoudness: 0.1, audible: true, midLoudness: 0.43)
        let after = response.update(sample: change, delta: 0.06, settings: settings) ?? 0
        t.expect(after > before + 0.12, "small midrange change was swallowed")
        var settled = after
        for _ in 0..<150 { settled = response.update(sample: change, delta: 0.03, settings: settings) ?? 0 }
        t.expect(abs(settled - before) < 0.01, "constant midrange input must settle, not keep flashing")
    }

}
