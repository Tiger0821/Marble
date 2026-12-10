import Foundation
import LyricsCore

/// `--lyrics-demo`: a pretend player looping an invented song, so the lyrics layer can be
/// checked without Music, Spotify, Automation access or the network. The lines are made up.
final class DemoPlayback {
    static let track = TrackInfo(id: "demo:paper-lanterns", title: "Paper Lanterns", artist: "The Invented Band",
                                 album: "Made-Up Album", duration: 48)

    /// Invented lines; the third uses enhanced word timing.
    static let lrc = """
    [ti:Paper Lanterns]
    [ar:The Invented Band]
    [00:02.00]Paper lanterns over quiet water
    [00:06.50]Counting boats that never learned to sail
    [00:11.00]<00:11.00>Hum <00:11.40>it <00:11.70>low, <00:12.30>the <00:12.60>harbour <00:13.40>keeps <00:13.90>the <00:14.20>tune<00:15.20>
    [00:16.00]
    [00:19.00]Every window holds a borrowed moon
    [00:23.50]Ink on fingers, maps of nowhere
    [00:28.00]We were early, we were almost on time
    [00:32.50]Fold the evening into little squares
    [00:37.00]Paper lanterns, paper lanterns
    [00:41.50]Drifting home
    """

    /// The edge light's colours for the demo song, which has no cover: invented, lantern orange,
    /// dusk violet and a pink.
    static let coverColors = [RGB(1.0, 0.48, 0.22), RGB(0.47, 0.3, 1.0), RGB(1.0, 0.27, 0.55)]

    /// A pretend beat for the demo song, which has no sound: two bars of four between line starts
    /// (4.5 s), from the first line. The Settings preview bounces to it too.
    static let bpm = 320.0 / 3
    static let firstBeat = 2.0

    var result: LyricsResult { .synced(Self.lrc) }

    private var timer: Timer?
    private var started = Monotonic.now()

    func start(_ update: @escaping (NowPlayingStatus) -> Void) {
        guard timer == nil else { return }
        started = Monotonic.now()
        let tick = { [weak self] in
            guard let self else { return }
            let now = Monotonic.now()
            let position = (now - self.started).truncatingRemainder(dividingBy: Self.track.duration)
            let np = NowPlaying(player: .music, state: .playing, track: Self.track, position: position, sampledAt: now)
            update(NowPlayingStatus(current: np, permissionProblems: [:], running: [.music]))
        }
        let t = Timer(timeInterval: NowPlayingService.interval, repeats: true) { _ in tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}
