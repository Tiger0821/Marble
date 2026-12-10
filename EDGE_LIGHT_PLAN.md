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
