import AppKit
import SwiftUI
import SongPickCore

/// Redraws the Songs tab when Draw a Song's settings or what it knows change.
final class SongsSettingsBridge: ObservableObject {
    private var token: NSObjectProtocol?

    init() {
        token = NotificationCenter.default.addObserver(forName: .marblePickChanged, object: nil, queue: .main) { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}

/// Settings › Songs: Draw a Song's mix, the chart's country and what Marble remembers.
struct SongsSettingsView: View {
    @ObservedObject var bridge: SongsSettingsBridge
    @State private var newness = SongPickSettings.shared.newness
    @State private var reading = false
    @State private var readNote: String?
    @State private var confirmForget = false
    private var s: SongPickSettings { .shared }
    private var data: SongPickData { MainActor.assumeIsolated { .shared } }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .center, spacing: 18) {
                Image(systemName: "shuffle")
                    .font(.system(size: 30, weight: .semibold))
                    .frame(width: 64, height: 64)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.08)))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Draw a Song").font(.title2.weight(.semibold))
                    Text("One song picked for you from what you play most, what you loved long ago and what's big in your country, started in Music. Or spin the globe on your wallpaper, or choose a country on it, and get a song from its top 100.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                VStack(spacing: 8) {
                    Button("Draw a Song") { MainActor.assumeIsolated { SongDraw.shared.draw() } }
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                    Button("Spin the Globe") { MainActor.assumeIsolated { SongDraw.shared.spinGlobe() } }
                        .controlSize(.large)
                    Button("Choose a Country…") { MainActor.assumeIsolated { SongDraw.shared.chooseCountry() } }
                        .buttonStyle(.link)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Mix").font(.headline)
                HStack(spacing: 10) {
                    Text("Familiar").font(.callout)
                    Slider(value: $newness, in: 0...1) { editing in
                        if !editing { s.newness = newness }
                    }
                    .frame(width: 320)
                    Text("New").font(.callout)
                }
                Text(mixText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                Text("Charts from").font(.headline)
                Picker("Charts from", selection: Binding(get: { s.country }, set: { s.country = $0 })) {
                    Text("Automatic (\(SongPickSettings.countryName(SongPickSettings.regionCode)))").tag("auto")
                    Divider()
                    ForEach(countries, id: \.self) { Text(SongPickSettings.countryName($0)).tag($0) }
                }
                .labelsHidden()
                .frame(width: 240)
                Text("The most-played songs on Apple Music there.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Your listening").font(.headline)
                HStack(spacing: 10) {
                    Text(libraryText).font(.callout)
                    Button(reading ? "Reading…" : "Read Again") { readAgain() }
                        .disabled(reading)
                }
                if let readNote {
                    Text(readNote).font(.callout).foregroundStyle(.orange)
                }
                HStack(spacing: 10) {
                    Toggle("Remember what I listen to", isOn: Binding(get: { s.remember }, set: { s.remember = $0 }))
                    Text(heardText).font(.callout).foregroundStyle(.secondary)
                    Button("Forget…") { confirmForget = true }
                        .disabled(MainActor.assumeIsolated { data.log.entries.isEmpty })
                }
                Text("Marble notes how long each song plays in Music or Spotify, including songs streamed from Apple Music that aren't in your library. It stays on this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Rechecked every 2 s: the switch is flipped in System Settings.
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let allowed = MusicUIPlayer.allowed
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: allowed ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(allowed ? Color.green : Color.orange)
                    Text(allowed
                         ? "Chart songs that aren't in your library start straight away, with Music staying in the background."
                         : "Chart songs that aren't in your library open in Music for you to press play. To start them straight away, allow Marble in Privacy & Security › Accessibility.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    if !allowed {
                        Button("Allow…") {
                            MusicUIPlayer.ask()
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                Toggle("Shortcuts in any app: ⌃⌥⌘D draws a song, ⌃⌥⌘G spins the globe", isOn: Binding(get: { s.hotKey }, set: { s.hotKey = $0 }))
                if MainActor.assumeIsolated({ SongDraw.shared.hotKeyTaken }) {
                    Text("Another app already uses one of them.").font(.callout).foregroundStyle(.orange)
                }
            }

            Spacer(minLength: 0)

            Text("Songs in your library start playing straight away. Marble starts a chart song that isn't in your library on its page in Music, in the background (with Accessibility allowed); click the card to open the song in Music. To look things up, Marble sends Apple only your country and the names of the artists you play most (Apple's free chart feed and iTunes Search). Your library and listening never leave this Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .alert("Forget what Marble heard?", isPresented: $confirmForget) {
            Button("Forget", role: .destructive) { MainActor.assumeIsolated { data.forgetListening() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Draw a Song forgets the songs it noted playing. Your Music library's own play counts stay as they are.")
        }
    }

    private var countries: [String] {
        SongPickSettings.countries.sorted { SongPickSettings.countryName($0) < SongPickSettings.countryName($1) }
    }

    private var mixText: String {
        switch newness {
        case ..<0.08: return "Only songs from your library: favourites and ones you haven't played in a while."
        case 0.92...: return "Only songs new to your library: the country chart and more by the artists you love."
        default:
            let p = Int((newness * 100).rounded())
            return "About \(100 - p)% from your library, \(p)% new to it (the chart and more by the artists you love)."
        }
    }

    private var libraryText: String {
        MainActor.assumeIsolated {
            guard let read = data.libraryRead else { return "Music library: not read yet. It's read on your first draw." }
            let f = RelativeDateTimeFormatter()
            f.unitsStyle = .full
            return "Music library: \(data.library.count.formatted()) songs, read \(f.localizedString(for: read, relativeTo: Date()))."
        }
    }

    private var heardText: String {
        let n = MainActor.assumeIsolated { data.log.entries.count }
        return n == 0 ? "Nothing yet" : "\(n.formatted()) songs heard"
    }

    private func readAgain() {
        reading = true
        readNote = nil
        Task { @MainActor in
            let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
            let outcome: SongPickData.LibraryOutcome = running ? await data.readLibrary() : .musicClosed
            reading = false
            switch outcome {
            case .read: readNote = nil
            case .musicClosed: readNote = "Open Music first, then try again."
            case .denied: readNote = "Marble isn't allowed to use Music: System Settings › Privacy & Security › Automation."
            case .failed(let why): readNote = "Couldn't read the library (\(why))."
            }
        }
    }
}
