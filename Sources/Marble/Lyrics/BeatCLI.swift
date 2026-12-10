import AVFoundation
import Foundation
import LyricsCore

/// Command-line tools for the edge light's beat bounce.
///
///   Marble --beats <audio file> [--summary]
///       Runs the beat detector over a file and prints the beats it finds, with their strength,
///       and the tempo they add up to.
enum BeatCLI {
    static func handle(_ args: [String]) -> Bool {
        if let i = args.firstIndex(of: "--beats"), i + 1 < args.count {
            beats(file: args[i + 1], summary: args.contains("--summary"))
            return true
        }
        return false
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
