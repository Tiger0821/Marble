# Edge Light: plan (agreed 2026-12-10)

Soft coloured light that comes in from the edges of the wallpaper while a song plays, in the
colours of the song's cover. It's Marble's own design. VoxelVerse has a similar idea under its own
name ([REFERENCE_NOTES.md](REFERENCE_NOTES.md)); we use none of its names, code or look.

**Colour is a deliberate exception** to "V1 is monochrome". It's off by default, so the wallpaper
stays black and white until you turn it on.

## How it behaves

- A switch in Settings › Lyrics, "Edge light". The Lyrics preview shows it.
- On the main screen's wallpaper, behind windows, between the bust and the lyrics. It's there in
  both lyrics modes (On Wallpaper and Floating).
- A few large, soft patches of light sit just outside the screen edges and fade toward the middle.
  - They drift slowly around the edges while the song plays.
  - They swell softly each time a new lyric line starts (Marble never hears the audio, so it
    follows the lyric timing, not the beat).
  - They fade out when the music pauses and come back when it plays.
  - When the song changes, the colours blend into the new cover's colours.
- Dark palettes add light (screen blend), so the bust's dots stay crisp. Light palettes tint the
  paper (multiply).
- It stops drawing whenever the wallpaper is paused or covered.

## Colours from the cover

1. Music: the artwork's raw data, through AppleScript (the same Automation access as lyrics).
2. Spotify: the artwork link it reports through AppleScript, downloaded from Spotify's image server.
3. If neither has artwork (Apple Music streams often don't): Apple's free iTunes Search API,
   which gets only the artist and album (or title), like LRCLIB.

The 2–3 most vivid, clearly different hues are picked and brightened so they glow. A
black-and-white cover gives the wallpaper's own ink colour. The demo song has invented colours.

## Stages

1. Colour picking (`LyricsCore`, with tests), artwork from Music and Spotify, iTunes Search
   fallback, demo colours.
2. The light itself (Core Animation layers, so the bust isn't redrawn for it), the per-line swell
   (tested), the Settings switch and preview, and `Marble --snapshot … --edge-light` to check it.
3. STATUS.md and REFERENCE_NOTES.md.

Not now: the large one-word-at-a-time lyrics from the same reference, and other screens.

# Beat bounce: plan (agreed 2026-12-10)

The user wants the light to bounce much harder, on the music's real beat. Only the edge light
bounces. The bust keeps its own "Bounce the bust on each line" switch.

## Hearing the beat

- Marble listens only to the sound of Music or Spotify, through Core Audio's public process taps
  (macOS 14.2+, `AudioHardwareCreateProcessTap`). It doesn't use the microphone, other apps or
  system sounds, and it doesn't use MediaRemote.
- macOS asks once for permission to record audio (`NSAudioCaptureUsageDescription`).
- Only the loudness is measured, in memory: overall and bass (the kick). No sound is kept, saved or
  sent anywhere.
- Each beat is found as it hits: the loudness jumps above its recent average. An adaptive
  threshold copes with loud and quiet songs, and a short minimum gap stops double hits.
- With no permission, no sound or an older macOS, the light falls back to the per-line swell.

## The punch

(Changed after 1.3, see "Gentler, and flowing" below.)

- On each beat the patches jump bigger and to full brightness, and reach further in from the
  edges. They fall back quickly, before the next beat.
- A Bounce slider (Subtle … Wild) sits under the Edge light switch, and starts high.
- The light updates at 60 fps while it's showing, so the punch is sharp.
- With Reduce Motion on, there's only a small brightness lift on the beat, nothing jumps.

## Stages

1. Beat detection in `LyricsCore` (a pure function of the samples), tested on made-up drum loops:
   it catches the kicks, skips hi-hats and silence, and copes with loud and quiet songs.
   `Marble --beats <audio file>` prints the beats it finds.
2. Listening: the Music and Spotify process tap, the permission text in Info.plist, and
   `Marble --listen`, which prints beats while a song plays without opening the wallpaper.
3. The punch, the Bounce slider and its preview, snapshots and a clip, STATUS.md.

## Gentler, and flowing (after 1.3)

The user found 1.3's punch too flashy ("閃"): they wanted it gentler, still on every beat, and
the light to move like water. It's our own design for the feel of their reference clip, not a copy.

- A beat swells the light in about 0.12 s and eases it back over about half a second, sinking a
  little below rest before it settles: at a usual tempo the light breathes with the music. At most
  22% bigger and barely brighter, so nothing flashes.
- The swell starts at the bottom middle of the screen and rolls up both sides to the top in 0.2 s.
- Each patch travels round the edges in a slow current, a lap every 2–3 minutes, some clockwise
  and some back the other way, so colours pass through each other. It's drawn out along its edge
  (about 1.35 times as long as it is deep) and that wobbles.
- Reduce Motion: no flowing and no swelling; a beat only brightens the light slightly.
