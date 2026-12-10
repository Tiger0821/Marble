import AVFoundation
import Foundation
import LyricsCore

/// Command-line checks for lining lyrics up by listening (`VoiceDetector`, `LyricAligner`,
/// `SyncCalibrator`). They read local audio files only; nothing is sent or saved.
///
///   Marble --voice <audio file> [--add <audio file>] [--truth <vocals file>] [--every 0.5]
///       Prints how much singing the detector hears through the file. `--add` mixes a second file
///       in (a song's music and vocals stems, say); `--truth` compares the scores with a vocals-only
///       file: how loud the voice really is at each moment.
///
///   Marble --align <audio file> "Artist" "Title" [--shift 2] [--lrc <file>]
///       Plays the file through the detector the way Marble listens to a song, with its lyrics
///       moved `--shift` seconds late, and prints each check and what Marble would do. A right
///       answer moves the lyrics by −shift.
enum SyncCLI {
    static func handle(_ args: [String]) -> Bool {
        func value(_ k: String) -> String? {
            guard let j = args.firstIndex(of: k), j + 1 < args.count else { return nil }
            return args[j + 1]
        }
        if let i = args.firstIndex(of: "--voice"), i + 1 < args.count {
            voice(args[i + 1], add: value("--add"), truth: value("--truth"), every: Double(value("--every") ?? "") ?? 0.5)
            return true
        }
        if let i = args.firstIndex(of: "--align"), i + 3 < args.count {
            align(args[i + 1], artist: args[i + 2], title: args[i + 3], shift: Double(value("--shift") ?? "") ?? 0,
                  lrc: value("--lrc"))
            return true
        }
        return false
    }

    /// The file's samples, left and right (the same for mono), and its rate.
    static func read(_ path: String) -> (left: [Float], right: [Float], rate: Double)? {
        guard let audio = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return nil }
        let format = audio.processingFormat
        let frames = AVAudioFrameCount(audio.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              (try? audio.read(into: buffer)) != nil, let data = buffer.floatChannelData else { return nil }
        let n = Int(buffer.frameLength)
        let left = Array(UnsafeBufferPointer(start: data[0], count: n))
        let right = format.channelCount > 1 ? Array(UnsafeBufferPointer(start: data[1], count: n)) : left
        return (left, right, format.sampleRate)
    }

    static func scores(_ left: [Float], _ right: [Float], rate: Double) -> [(TimeInterval, Double)] {
        var d = VoiceDetector(sampleRate: rate)
        var out: [(TimeInterval, Double)] = []
        d.process(left: left, right: right) { out.append(($0, $1)) }
        return out
    }

    private static func load(_ path: String) -> (left: [Float], right: [Float], rate: Double) {
        guard let a = read(path) else {
            print("error: can't read \(path)")
            exit(1)
        }
        return a
    }

    private static func voice(_ path: String, add: String?, truth: String?, every: Double) {
        var a = load(path)
        if let add {
            let b = load(add)
            let n = min(a.left.count, b.left.count)
            a.left = (0..<n).map { a.left[$0] + b.left[$0] }
            a.right = (0..<n).map { a.right[$0] + b.right[$0] }
        }
        let s = scores(a.left, a.right, rate: a.rate)
        let per = max(1, Int((every / VoiceDetector.hopSeconds).rounded()))
        // How loud the vocals-only file is in each 50 ms, as 0…1 over its own range.
        var real: [Double]?
        if let truth {
            let v = load(truth)
            let hop = Int((a.rate * VoiceDetector.hopSeconds).rounded())
            let db = stride(from: 0, to: v.left.count - hop, by: hop).map { i -> Double in
                var e = 0.0
                for k in i..<(i + hop) { let m = Double(v.left[k] + v.right[k]) / 2; e += m * m }
                return 10 * log10(e / Double(hop) + 1e-12)
            }
            let top = db.max() ?? 0
            real = db.map { min(1, max(0, ($0 - (top - 30)) / 30)) }
        }
        for i in stride(from: 0, to: s.count, by: per) {
            let chunk = s[i..<min(s.count, i + per)]
            let mean = chunk.map(\.1).reduce(0, +) / Double(chunk.count)
            var line = String(format: "%7.1f  %.2f  %@", s[i].0, mean, bar(mean))
            if let real, i < real.count {
                let r = real[i..<min(real.count, i + per)].reduce(0, +) / Double(min(real.count, i + per) - i)
                line += String(format: "   vocals %.2f  %@", r, bar(r))
            }
            print(line)
        }
        if let real {
            let n = min(real.count, s.count)
            let x = s.prefix(n).map(\.1), y = Array(real.prefix(n))
            let r = LyricAligner.correlation(LyricAligner.smoothed(x, radius: 2), y, where: nil, minCount: 10) ?? .nan
            let on = (0..<n).filter { y[$0] > 0.5 }.map { x[$0] }, off = (0..<n).filter { y[$0] < 0.1 }.map { x[$0] }
            func avg(_ z: [Double]) -> Double { z.isEmpty ? .nan : z.reduce(0, +) / Double(z.count) }
            print(String(format: "correlation with the vocals: %.2f; mean score while singing %.2f, while not %.2f",
                         r, avg(on), avg(off)))
        }
    }

    private static func bar(_ v: Double) -> String {
        String(repeating: "▮", count: Int((max(0, min(1, v)) * 20).rounded()))
    }

    private static func align(_ path: String, artist: String, title: String, shift: Double, lrc: String?) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let a = load(path)
        let length = Double(a.left.count) / a.rate
        let heardAll = scores(a.left, a.right, rate: a.rate).map { LyricAligner.Heard(position: $0.0, voice: $0.1) }
        Task {
            let result: LyricsResult
            if let lrc, let text = try? String(contentsOfFile: lrc, encoding: .utf8) {
                result = .synced(text)
            } else {
                let client = LRCLIBClient(cache: LyricsCache(directory: LyricsCLI.cacheDirectory))
                client.backup = NetEaseLyrics()
                result = (try? await client.lyrics(for: LyricsQuery(artist: artist, title: title, duration: length))) ?? .notFound
            }
            guard var lyrics = result.lyrics, lyrics.isSynced else {
                print("No synced lyrics for that song.")
                exit(1)
            }
            lyrics.lines = lyrics.lines.map { l in
                var l = l
                l.time = l.time.map { $0 + shift }
                l.words = l.words?.map { LyricWord(text: $0.text, start: $0.start + shift) }
                return l
            }
            let tl = LyricTimeline(lyrics, duration: length)
            print(String(format: "%d lines over %.0f s, moved %+.2f s late; the right answer is %+.2f s", tl.lines.count, length, shift, -shift))
            if CommandLine.arguments.contains("--whole") {
                // The whole song at once: the best offsets for each measure.
                let pts = LyricAligner.curve(heardAll, timeline: tl, around: 0, range: 12)
                func top(_ name: String, _ f: (LyricAligner.Point) -> Double?) {
                    let ranked = pts.compactMap { p in f(p).map { (p.offset, $0) } }.sorted { $0.1 > $1.1 }
                    var picked: [(Double, Double)] = []
                    for c in ranked where !picked.contains(where: { abs($0.0 - c.0) < 0.6 }) {
                        picked.append(c)
                        if picked.count == 4 { break }
                    }
                    print("  \(name): " + picked.map { String(format: "%+.2f s (%.3f)", $0.0, $0.1) }.joined(separator: ", "))
                }
                top("best", { $0.r })
                exit(0)
            }
            var cal = SyncCalibrator(now: 0)
            var offset = 0.0
            var t = 1.0
            while t <= length {
                if t >= cal.nextCheck {
                    let heard = heardAll.filter { $0.position > t - LyricAligner.window && $0.position <= t }
                    let est = LyricAligner.estimate(heard, timeline: tl, current: offset)
                    let before = cal.phase
                    let moved = cal.check(est?.offset, current: offset, now: t)
                    var note = est.map { String(format: "heard %+.2f s (match %.2f, lead %.2f)", $0.offset, $0.match, $0.lead) } ?? "can't tell"
                    if let moved {
                        offset = moved
                        note += String(format: "  → lyrics moved to %+.2f s", moved)
                    }
                    if cal.phase != before { note += "  [\(cal.phase)]" }
                    print(String(format: "%6.1f  %@", t, note))
                    if cal.phase == .done { break }
                }
                t += 1
            }
            print(String(format: "Final: %+.2f s (%@), %@", offset, abs(offset + shift) <= 0.3 ? "right" : "WRONG", "\(cal.phase)"))
            exit(0)
        }
        RunLoop.main.run()
    }
}
