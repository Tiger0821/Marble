# Lyrics: implementation plan (waiting for your OK)

Lyrics are a feature inside Marble, not a separate app, and are **off until you turn them on** in
the menu. Features and reference notes are in [REFERENCE_NOTES.md](REFERENCE_NOTES.md).

## How it behaves

- **Two display modes**
  - *On wallpaper* (default): lyrics live in the wallpaper itself, behind your windows, on the main
    screen in the column opposite the bust. They pause and resume with the wallpaper.
  - *Floating*: a click-through panel above your windows. ⌃⌥⌘L (or a menu item) toggles edit mode
    so you can drag and resize it; Esc leaves edit mode. Its position is remembered.
- **Players**: Apple Music and Spotify, read through AppleScript. Marble only talks to a player that
  is already running, so it never launches one.
  - It polls every 0.5 s, plus each player's "track changed" notification for instant updates.
  - The first time you enable lyrics, macOS asks for Automation permission. If you deny it, a
    menu item opens the right System Settings page, and Marble falls back to plain lyrics.
- **Lyrics**: from the free LRCLIB API.
  - Lookup: exact match first, then search.
  - Preference: timed lyrics, then plain text, then "No lyrics found".
  - Cached on disk, keyed by artist + title. The cache also stores the duration and refetches if
    it differs by more than 3 s. "Not found" results expire after a while.
  - Requests send only the song title, artist, album and duration, with a generic User-Agent.
- **Sync**: a clock interpolates the playback position between polls. Big jumps count as seeks.
  - Each frame is drawn straight from that clock, so motion is smooth at 60/120 Hz.
  - The current line is found by binary search.
  - Word progress is spread across the line by character count; the lyrics' own word timing is
    used when present.
  - Each song gets its own saved offset, adjustable in ±0.5 s steps.
- **Five original styles** behind a `LyricStyle` protocol: Karaoke fill, Fade-slide, Pop, Blur focus
  and Typewriter. Each is a pure function of time, so styles stay correct after a seek.
- **Look**: monochrome by default, using the wallpaper's palette (white on Black, ink on White).
  - Settings: font, size, weight, colors, glow, alignment, 1–3 lines and opacity.
  - Optional auto color from the album art.
- **Optional "React to lyrics"** (off by default): each new line sends a soft ripple through the
  bust.

## Code layout

- **`LyricsCore`**: a new library target, Foundation only, with unit tests.
  - Models, LRC parser and line/word timing.
  - Playback clock.
  - LRCLIB client and disk cache.
- **`Sources/Marble/Lyrics/`**:
  - Now-playing services for Music and Spotify, and a serial-queue AppleScript runner.
  - Sync engine and controller.
  - Floating panel and hotkey.
  - Settings window, styles and album-art color.
- **Existing files touched**: `Package.swift`, `Info.plist` (Automation usage text),
  `AppDelegate` (Lyrics submenu), `WallpaperController` (lyrics layer on the main screen),
  `CLI` (`--now-playing`, `--lyrics` debug commands) and `build-app.sh` (optional stable signing
  identity).

## Build order (each stage: build, run tests, commit, then a "try this" note for you)

1. Now playing printed to the console: `Marble --now-playing` while Music plays.
2. Lyrics fetching and parsing: `Marble --lyrics "Artist" "Title"`, plus unit tests.
3. A plain lyrics layer on the wallpaper showing the current line.
4. The five animation styles.
5. Settings window, menu items and floating mode.

**Sub-agents:** I write the shared interfaces first (models, service and style protocols). Then
three agents work in parallel on separate files:
- now-playing services;
- LyricsCore, LRCLIB and tests;
- the five styles.

I wire the app files together myself, and a final review agent checks the whole change.
Tests run with both `swift test` and `xcodebuild … test`.

## Known limitations (expected)

- **Browser music** (YouTube, web players) isn't supported. That would need a browser extension.
- **Spotify** isn't installed on this Mac, so only Apple Music can be tested live.
- **Lyrics coverage** depends on LRCLIB. Line-timed lyrics give estimated, not exact, word timing.
- **Ad-hoc signing** makes macOS ask for Automation permission again after each rebuild, unless
  you set a stable signing identity.
