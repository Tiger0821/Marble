import AppKit
import LyricsCore
import SongPickCore

/// Notes how long each song plays in Music and Spotify, from the notices the players post
/// whenever playback changes (no Automation access needed, nothing polled). Only on this Mac.
@MainActor
final class ListeningRecorder {
    private let data = SongPickData.shared
    private var trackers: [PlayerKind: ListenTracker] = [:]
    private var observers: [NSObjectProtocol] = []
    private var settingsObserver: NSObjectProtocol?

    func start() {
        settingsObserver = NotificationCenter.default.addObserver(forName: .marblePickChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
        apply()
    }

    private func apply() {
        let want = SongPickSettings.shared.remember
        if want, observers.isEmpty { listen() }
        if !want, !observers.isEmpty { stopListening() }
    }

    private func listen() {
        let dnc = DistributedNotificationCenter.default()
        for p in PlayerKind.allCases {
            observers.append(dnc.addObserver(forName: Notification.Name(p.changeNotification), object: nil, queue: .main) { [weak self] n in
                let info = n.userInfo
                MainActor.assumeIsolated { self?.notice(p, info) }
            })
        }
    }

    private func stopListening() {
        flush()
        let dnc = DistributedNotificationCenter.default()
        observers.forEach(dnc.removeObserver)
        observers.removeAll()
        trackers.removeAll()
    }

    /// Ends every song in progress and saves (Marble quitting).
    func flush() {
        let now = Date()
        for p in Array(trackers.keys) {
            if let done = trackers[p]?.flush(at: now) { data.record(done) }
        }
        data.saveLogNow()
    }

    private func notice(_ player: PlayerKind, _ info: [AnyHashable: Any]?) {
        let info = info ?? [:]
        let state = PlaybackState(scriptValue: (info["Player State"] as? String) ?? "")
        var track: ListenTracker.Track?
        if state != .stopped, let title = info["Name"] as? String, !title.trimmingCharacters(in: .whitespaces).isEmpty {
            let ms = (info[player == .music ? "Total Time" : "Duration"] as? NSNumber)?.doubleValue ?? 0
            let spotifyID = info["Track ID"] as? String ?? ""
            if !spotifyID.hasPrefix("spotify:ad:") {
                track = ListenTracker.Track(title: title, artist: (info["Artist"] as? String) ?? "",
                                            album: (info["Album"] as? String) ?? "",
                                            libraryID: player == .music ? MusicScripts.persistentID(fromNotice: info["PersistentID"]) : nil,
                                            duration: ms / 1000)
            }
        }
        if let done = trackers[player, default: ListenTracker()].update(track, playing: state == .playing, at: Date()) {
            data.record(done)
        }
    }
}
