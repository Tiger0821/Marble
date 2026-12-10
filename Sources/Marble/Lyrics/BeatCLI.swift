import AVFoundation
import CoreAudio
import Foundation
import LyricsCore

/// Command-line tools for the edge light's beat bounce.
///
///   Marble --beats <audio file> [--summary]
///       Runs the beat detector over a file and prints the beats it finds, with their strength,
///       and the tempo they add up to.
///
///   Marble --listen [music|spotify] [--seconds 30]
///       Listens to the player's sound the way the edge light does and prints each beat as it's
///       heard. Without a player named, it picks whichever is playing. Only loudness is measured;
///       nothing is saved. Run it from the app bundle (Marble.app/Contents/MacOS/Marble) so macOS
///       asks for the audio permission in Marble's name.
enum BeatCLI {
    static func handle(_ args: [String]) -> Bool {
        if let i = args.firstIndex(of: "--beats"), i + 1 < args.count {
            beats(file: args[i + 1], summary: args.contains("--summary"))
            return true
        }
        if let i = args.firstIndex(of: "--listen") {
            let named = i + 1 < args.count ? PlayerKind(rawValue: args[i + 1].lowercased()) : nil
            let seconds = args.firstIndex(of: "--seconds").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 30
            listen(named, seconds: seconds)
            return true
        }
        return false
    }

    private static func listen(_ named: PlayerKind?, seconds: Double) {
        guard #available(macOS 14.2, *) else {
            print("error: listening needs macOS 14.2 or later")
            exit(1)
        }
        let playing = PlayerKind.allCases.first { p in
            BeatListener.processObjects(bundlePrefix: p.bundleID).contains { isPlaying($0) }
        }
        let player = named ?? playing ?? .music
        let listener = BeatListener()
        var heard: [Beat] = []
        let started = Monotonic.now()
        listener.onBeat = { b in
            heard.append(b)
            let bar = String(repeating: "▮", count: Int((b.strength * 10).rounded()))
            let bpm = tempo(heard).map { String(format: "  ~%.0f BPM", $0) } ?? ""
            print(String(format: "  %6.2f  %.2f  %@%@", b.time - started, b.strength, bar, bpm))
        }
        listener.onHearingChange = { print($0 ? "hearing sound" : "sound stopped") }
        guard listener.listen(to: player) else {
            print("\(player.displayName) isn't making sound yet (no audio process). Start a song, then run this again.")
            exit(1)
        }
        print("Listening to \(player.displayName) for \(Int(seconds)) s. Only loudness is measured; nothing is saved.")
        print(String(format: "Output latency: %.0f ms", (BeatListener.defaultOutputDevice().map(BeatListener.outputLatency) ?? 0) * 1000))
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if !listener.hearing {
                print("Hearing nothing. Is a song playing, and is Marble allowed under System Settings ›")
                print("Privacy & Security › Screen & System Audio Recording?")
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        listener.stop()
        print(String(format: "%d beats in %.0f s%@", heard.count, Monotonic.now() - started,
                     tempo(heard).map { String(format: ", about %.0f BPM", $0) } ?? ""))
    }

    @available(macOS 14.2, *)
    private static func isPlaying(_ process: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    private static func beats(file: String, summary: Bool) {
        let audio: AVAudioFile
        do { audio = try AVAudioFile(forReading: URL(fileURLWithPath: file)) } catch {
            print("error: can't read \(file): \(error.localizedDescription)")
            exit(1)
        }
        let format = audio.processingFormat
        var detector = BeatDetector(sampleRate: format.sampleRate)
        var found: [Beat] = []
        let chunk: AVAudioFrameCount = 4096
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { exit(1) }
        var mono = [Float](repeating: 0, count: Int(chunk))
        while audio.framePosition < audio.length {
            do { try audio.read(into: buffer, frameCount: chunk) } catch { break }
            let n = Int(buffer.frameLength), channels = Int(format.channelCount)
            guard n > 0, let data = buffer.floatChannelData else { break }
            for f in 0..<n {
                var sum: Float = 0
                for c in 0..<channels { sum += data[c][f] }
                mono[f] = sum / Float(channels)
            }
            mono.withUnsafeBufferPointer { detector.process(UnsafeBufferPointer(rebasing: $0[0..<n])) { found.append($0) } }
        }
        let seconds = Double(audio.length) / format.sampleRate
        print(String(format: "%d beats in %.1f s%@", found.count, seconds, tempo(found).map { String(format: ", about %.0f BPM", $0) } ?? ""))
        if summary { return }
        for b in found {
            let bar = String(repeating: "▮", count: Int((b.strength * 10).rounded()))
            print(String(format: "  %7.2f  %.2f  %@", b.time, b.strength, bar))
        }
    }

    /// Beats a minute from the median gap between beats, folded into 70…180.
    static func tempo(_ beats: [Beat]) -> Double? {
        let gaps = zip(beats.dropFirst(), beats).map { $0.time - $1.time }.filter { $0 > 0.2 && $0 < 2 }.sorted()
        guard gaps.count >= 4 else { return nil }
        var bpm = 60 / gaps[gaps.count / 2]
        while bpm < 70 { bpm *= 2 }
        while bpm > 180 { bpm /= 2 }
        return bpm
    }
}
