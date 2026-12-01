import Foundation

/// Explicit user choice; this policy does not classify music or inspect playback metadata.
public enum MusicPreset: String, CaseIterable, Sendable {
    case piano, pop
}

public struct MusicSettings: Equatable, Sendable {
    public var preset: MusicPreset
    public var strength: Double {
        didSet { strength = Self.bound(strength, 0...1, fallback: 0.6) }
    }
    /// Smoothness control: fast attack is retained; increased smoothing mainly softens release.
    public var smoothing: Double {
        didSet { smoothing = Self.bound(smoothing, 0.04...1, fallback: 1) }
    }
    public var silenceDelay: Double {
        didSet { silenceDelay = Self.bound(silenceDelay, 1...30, fallback: 5) }
    }

    public init(preset: MusicPreset = .pop, strength: Double = 0.6,
                smoothing: Double = 1, silenceDelay: Double = 5) {
        self.preset = preset
        self.strength = Self.bound(strength, 0...1, fallback: 0.6)
        self.smoothing = Self.bound(smoothing, 0.04...1, fallback: 1)
        self.silenceDelay = Self.bound(silenceDelay, 1...30, fallback: 5)
    }

    private static func bound(_ value: Double, _ range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
    }
}

/// Normalized on-device analysis features. `audible` comes from the source's noise gate,
/// independently of its relative loudness normalization; it is not an app's play/pause state.
public struct MusicSample: Equatable, Sendable {
    public let loudness: Double
    public let bassLoudness: Double
    public let audible: Bool
    public let midLoudness: Double

    public init(loudness: Double, bassLoudness: Double, audible: Bool, midLoudness: Double? = nil) {
        self.loudness = loudness.isFinite ? min(max(loudness, 0), 1) : 0
        self.bassLoudness = bassLoudness.isFinite ? min(max(bassLoudness, 0), 1) : 0
        self.audible = audible
        let mid = midLoudness ?? loudness
        self.midLoudness = mid.isFinite ? min(max(mid, 0), 1) : 0
    }
}

/// Pure response policy. No capture, scheduling or LED writes occur here.
/// The single lighting owner applies scene/brightness limits and transition fades.
public struct MusicResponse: Sendable {
    public private(set) var isBreathing = true
    private var quietSeconds: Double = 0
    private var audibleSeconds: Double = 0
    private var intensity: Double = 0
    private var previousBass: Double = 0
    private var midBaseline: Double?

    public init() {}

    /// Returns normalized intensity, or nil while silence fallback requests breathing.
    /// Invalid/nonpositive deltas do not advance state. Long callback gaps count at most
    /// 250 ms: an unobserved interval must not instantly satisfy either debounce.
    public mutating func update(sample: MusicSample, delta: Double, settings: MusicSettings) -> Double? {
        guard delta.isFinite, delta > 0 else { return isBreathing ? nil : intensity }
        let elapsed = min(delta, 0.25)
        if sample.audible {
            quietSeconds = 0
            audibleSeconds = min(audibleSeconds + elapsed, 0.06)
            if audibleSeconds >= 0.06 - 1e-9 { isBreathing = false }
        } else {
            audibleSeconds = 0
            quietSeconds = min(quietSeconds + elapsed, settings.silenceDelay)
            if quietSeconds >= settings.silenceDelay - 1e-9 { isBreathing = true }
        }

        let energy = sample.audible ? sample.loudness : 0
        let bass = sample.audible ? sample.bassLoudness : 0
        let mid = sample.audible ? sample.midLoudness : 0
        let midReference = midBaseline ?? mid
        let midDeviation = mid - midReference
        midBaseline = midReference + (mid - midReference) * -expm1(-elapsed / 0.45)
        let midAccent = abs(midDeviation) > 0.003 ? min(max(midDeviation * 5, -0.4), 0.4) : 0
        let softness = (settings.smoothing - 0.04) / 0.96
        let target: Double
        let attack: Double
        let release: Double
        switch settings.preset {
        case .piano:
            // A raised floor and narrow range keep soft passages gently visible.
            target = 0.28 + settings.strength * 0.42 * sqrt(energy)
            attack = 0.05 + softness * 0.05
            release = 0.2 + softness * 0.4
        case .pop:
            // Expand the useful musical range instead of keeping a bright baseline.
            // This is driven by the current signal/onset, never a periodic beat generator.
            let onset = max(0, bass - previousBass)
            // Reserve transient headroom so dense/loud music does not sit at the ceiling.
            let drive = min(1, 0.85 * (0.65 * energy + 0.35 * bass) + 0.25 * onset + midAccent)
            let contrast = pow(min(max((drive - 0.15) / 0.7, 0), 1), 1.8)
            target = 0.02 + settings.strength * 0.98 * contrast
            attack = 0.025 + softness * 0.025
            release = 0.07 + softness * 0.2

        }
        previousBass = bass
        let timeConstant = target > intensity ? attack : release
        intensity += (target - intensity) * -expm1(-elapsed / timeConstant)
        intensity = min(max(intensity, 0), 1)
        return isBreathing ? nil : intensity
    }
}
