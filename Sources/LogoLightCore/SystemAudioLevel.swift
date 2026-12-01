import CoreAudio
import Foundation

/// The sound this Mac is playing, as a `SoundLevelSource`.
public enum SystemSound {
    /// A source for the system's audio, or `nil` before macOS 14.2, which has no process taps.
    @MainActor
    public static func source() -> SoundLevelSource? {
        if #available(macOS 14.2, *) { return SystemAudioLevel() }
        return nil
    }
}

/// Hears the sound the Mac is playing through a Core Audio process tap on every process's output,
/// and meters it (`LoudnessMeter`). Nothing is recorded: each buffer is reduced to its level and dropped.
///
/// The tap needs the user's permission, "System Audio Recording Only" (System Settings › Privacy &
/// Security › Screen & System Audio Recording), which macOS asks for the first time; the app's
/// `NSAudioCaptureUsageDescription` gives the reason. The tap is read through a private aggregate
/// device made of it and the default output device, as Apple's sample code does, and set up again when
/// the default output device changes (headphones plugged in, say).
@available(macOS 14.2, *)
@MainActor
public final class SystemAudioLevel: SoundLevelSource {
    private let meter = AudioFeatureMeter()
    private let queue = DispatchQueue(label: "app.logolight.sound", qos: .userInteractive)
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var isListening = false
    private var lastFailure: SoundError?

    public init() {}

    public var loudness: Double { meter.sample.loudness }
    public var musicSample: MusicSample { meter.sample }
    // A quiet or suspended output can stop delivering buffers. The meter reports silence
    // for stale samples, and the tap stays open to hear the next playback.
    public var captureError: SoundError? { lastFailure }

    public func start() throws {
        guard !isListening else { return }
        isListening = true
        lastFailure = nil
        do {
            try open()
            try observeDefaultOutputDevice()
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        isListening = false
        lastFailure = nil
        if let outputListener {
            var address = Self.defaultOutputAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, outputListener)
            self.outputListener = nil
        }
        close()
        meter.reset()
    }

    // MARK: - The tap

    private func open() throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = "LogoLight"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr, tapID != kAudioObjectUnknown else { throw SoundError.cannotListen(status: status) }
        tap = tapID

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
        guard status == noErr else { throw SoundError.cannotListen(status: status) }
        guard format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32, format.mSampleRate > 0
        else { throw SoundError.cannotListen(status: kAudioHardwareUnsupportedOperationError) }
        let sampleRate = format.mSampleRate

        var aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "LogoLight Sound",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        if let outputUID = Self.defaultOutputUID() {
            aggregateDescription[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
            aggregateDescription[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
        }
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregateID)
        guard status == noErr, aggregateID != kAudioObjectUnknown else { throw SoundError.cannotListen(status: status) }
        aggregate = aggregateID

        let meter = self.meter
        var procID: AudioDeviceIOProcID?
        // Runs on the audio queue, so it mustn't inherit this method's main-actor isolation.
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { @Sendable _, input, _, _, _ in
            meter.add(input, sampleRate: sampleRate)
        }
        guard status == noErr, let procID else { throw SoundError.cannotListen(status: status) }
        self.procID = procID
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw SoundError.cannotListen(status: status) }
    }

    private func close() {
        if let procID {
            AudioDeviceStop(aggregate, procID)
            AudioDeviceDestroyIOProcID(aggregate, procID)
            self.procID = nil
        }
        if aggregate != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregate)
            aggregate = AudioObjectID(kAudioObjectUnknown)
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = AudioObjectID(kAudioObjectUnknown)
        }
    }

    // MARK: - The output device

    private static var defaultOutputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    /// The default output device's UID, or `nil` if there's none (then the aggregate is the tap alone).
    private static func defaultOutputUID() -> String? {
        var address = defaultOutputAddress
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown
        else { return nil }
        address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    /// Sets the tap up again when the default output device changes: the aggregate device was built
    /// around the old one.
    private func observeDefaultOutputDevice() throws {
        var address = Self.defaultOutputAddress
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.isListening else { return }
                self.close()
                self.meter.reset()
                do { try self.open(); self.lastFailure = nil }
                catch { self.close(); self.lastFailure = (error as? SoundError) ?? .cannotListen(status: -1) }
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        guard status == noErr else { throw SoundError.cannotListen(status: status) }
        outputListener = listener
    }
}
