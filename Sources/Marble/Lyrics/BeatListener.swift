import AudioToolbox
import CoreAudio
import Foundation
import LyricsCore

/// Hears the music player's own sound and finds its beats, for the edge light's bounce.
///
/// It taps only Music's or Spotify's processes, with Core Audio's public process taps (macOS 14.2+);
/// no microphone, no other apps. The sound is measured for loudness as it passes and never kept,
/// saved or sent. macOS asks once for permission (`NSAudioCaptureUsageDescription`); without it the
/// tap hears silence, which shows as `hearing == false`.
@available(macOS 14.2, *)
final class BeatListener {
    /// A beat on the `Monotonic` clock, moved later by the output's latency so it lands when it's
    /// heard. Called on the main queue.
    var onBeat: ((Beat) -> Void)?
    /// Called on the main queue when sound starts or stops coming through.
    var onHearingChange: ((Bool) -> Void)?
    /// Whether sound came through in the last two seconds (false: nothing playing, or no permission).
    private(set) var hearing = false
    private(set) var processes: [AudioObjectID] = []

    private let queue = DispatchQueue(label: "local.marble.beats", qos: .userInteractive)
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?

    // Only touched on `queue` once the device has started.
    private var detector = BeatDetector(sampleRate: 48_000)
    private var rate = 48_000.0
    private var samples = 0
    private var mono = [Float](repeating: 0, count: 4096)
    private var lastSound = -Double.infinity
    private var heard = false
    private var hostOffset = 0.0
    private var latency = 0.0

    deinit { stop() }

    /// Listens to `player`, or keeps listening if it already is. Starts again when the player's
    /// processes change (it was restarted). False if the player has no audio process yet.
    @discardableResult
    func listen(to player: PlayerKind) -> Bool {
        let ids = Self.processObjects(bundlePrefix: player.bundleID)
        if ids == processes, proc != nil { return true }
        stop()
        guard !ids.isEmpty else { return false }
        do {
            try start(ids)
            return true
        } catch {
            FileHandle.standardError.write(Data("[beats] \(error)\n".utf8))
            stop()
            return false
        }
    }

    func stop() {
        if let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        proc = nil
        aggregate = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
        processes = []
        if hearing {
            hearing = false
            onHearingChange?(false)
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let step: String, status: OSStatus
        var description: String { "\(step) failed (\(status))" }
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr { throw Failure(step: step, status: status) }
    }

    private func start(_ ids: [AudioObjectID]) throws {
        let description = CATapDescription(monoMixdownOfProcesses: ids)
        description.uuid = UUID()
        description.name = "Marble beats"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap), "creating the tap")

        let output = Self.defaultOutputDevice()
        var settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Marble beats",
            kAudioAggregateDeviceUIDKey: "local.marble.beats." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        if let uid = output.flatMap(Self.uid) {
            settings[kAudioAggregateDeviceMainSubDeviceKey] = uid
            settings[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: uid]]
        }
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate), "creating the device")

        var format = AudioStreamBasicDescription()
        try check(Self.get(tap, kAudioTapPropertyFormat, &format), "reading the format")
        rate = format.mSampleRate > 0 ? format.mSampleRate : 48_000
        detector = BeatDetector(sampleRate: rate)
        samples = 0
        lastSound = -.infinity
        heard = false
        latency = output.map(Self.outputLatency) ?? 0
        hostOffset = Monotonic.now() - Self.seconds(AudioGetCurrentHostTime())

        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, queue) { [weak self] _, input, inputTime, _, _ in
            self?.receive(input, inputTime)
        }, "adding the reader")
        try check(AudioDeviceStart(aggregate, proc), "starting")
        processes = ids
    }

    /// On `queue`: mixes the buffers to mono, feeds the detector and passes beats to the main queue.
    private func receive(_ input: UnsafePointer<AudioBufferList>, _ time: UnsafePointer<AudioTimeStamp>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, first.mDataByteSize > 0 else { return }
        let channels = max(1, Int(first.mNumberChannels))
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
        if mono.count < frames { mono = [Float](repeating: 0, count: frames) }
        var peak: Float = 0
        mono.withUnsafeMutableBufferPointer { out in
            for f in 0..<frames { out[f] = 0 }
            var count = 0
            for b in buffers {
                guard let data = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let ch = max(1, Int(b.mNumberChannels))
                for f in 0..<min(frames, Int(b.mDataByteSize) / 4 / ch) {
                    for c in 0..<ch { out[f] += data[f * ch + c] }
                }
                count += ch
            }
            let scale = 1 / Float(max(1, count))
            for f in 0..<frames {
                out[f] *= scale
                peak = max(peak, abs(out[f]))
            }
        }

        let now = Monotonic.now()
        let start = time.pointee.mFlags.contains(.hostTimeValid) ? Self.seconds(time.pointee.mHostTime) + hostOffset : now
        let before = Double(samples) / rate
        let delay = latency
        mono.withUnsafeBufferPointer { buf in
            detector.process(UnsafeBufferPointer(rebasing: buf[0..<frames])) { beat in
                let at = start + (beat.time - before) + delay
                DispatchQueue.main.async { [weak self] in self?.onBeat?(Beat(time: at, strength: beat.strength)) }
            }
        }
        samples += frames

        if peak > 1e-5 { lastSound = now }
        let hearingNow = now - lastSound < 2
        if hearingNow != heard {
            heard = hearingNow
            DispatchQueue.main.async { [weak self] in
                guard let self, self.proc != nil else { return }
                self.hearing = hearingNow
                self.onHearingChange?(hearingNow)
            }
        }
    }

    // MARK: Core Audio lookups

    /// The audio process objects whose bundle ID starts with `prefix` (the app and its helpers).
    static func processObjects(bundlePrefix prefix: String) -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { id in
            var bundle: CFString = "" as CFString
            guard get(id, kAudioProcessPropertyBundleID, &bundle) == noErr else { return false }
            return (bundle as String).hasPrefix(prefix)
        }.sorted()
    }

    static func defaultOutputDevice() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        guard get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    static func uid(_ device: AudioObjectID) -> String? {
        var uid: CFString = "" as CFString
        return get(device, kAudioDevicePropertyDeviceUID, &uid) == noErr ? uid as String : nil
    }

    /// Seconds between a sample leaving the player and reaching the speakers or headphones,
    /// as the device reports it (Bluetooth is much later than built-in speakers). At most 0.5 s.
    static func outputLatency(_ device: AudioObjectID) -> Double {
        var rate = 0.0, latency: UInt32 = 0, safety: UInt32 = 0, buffer: UInt32 = 0
        _ = get(device, kAudioDevicePropertyNominalSampleRate, &rate, scope: kAudioObjectPropertyScopeGlobal)
        _ = get(device, kAudioDevicePropertyLatency, &latency, scope: kAudioObjectPropertyScopeOutput)
        _ = get(device, kAudioDevicePropertySafetyOffset, &safety, scope: kAudioObjectPropertyScopeOutput)
        _ = get(device, kAudioDevicePropertyBufferFrameSize, &buffer, scope: kAudioObjectPropertyScopeOutput)
        var streamLatency: UInt32 = 0
        var address = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size >= 4 {
            var streams = [AudioObjectID](repeating: 0, count: Int(size) / 4)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr, let s = streams.first {
                _ = get(s, kAudioStreamPropertyLatency, &streamLatency)
            }
        }
        guard rate > 0 else { return 0 }
        return min(0.5, Double(latency + safety + buffer + streamLatency) / rate)
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    @discardableResult
    private static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> OSStatus {
        var address = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
    }

    private func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> OSStatus {
        Self.get(object, selector, &value)
    }

    private static func seconds(_ hostTime: UInt64) -> Double {
        Double(AudioConvertHostTimeToNanos(hostTime)) / 1e9
    }
}
