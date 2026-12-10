# Reference notes — desktop lyrics for Marble

Inspiration: **VoxelVerse** by the makers of VoxelWall
([site](https://voxelwall.app/verse), [Instagram demo](https://www.instagram.com/p/DgpmpOdRIs1/)).
Researched 2026-12-10. VoxelVerse is used only as a reference for features and overall feel.
Marble's lyrics feature uses none of its code, assets, fonts, style names or branding, and its
paid app was not downloaded or inspected.

## What it is

- A separate paid desktop app, $9.98 one-time ($4.99 for VoxelWall owners, $29.97 bundled with
  VoxelWall). Windows plus Apple silicon Macs on macOS 15+. Running it alongside their wallpaper
  app needs macOS 26+.
- It shows animated lyrics, synced to whatever is playing, "right on your desktop". It runs
  independently, or next to their live wallpaper app.
- **Sync**: it follows the playback position reported by the player. It uses word-level timing
  when the lyrics provide it, and otherwise estimates word timing from line timing. It never listens
  to the audio; lyric searches send only the title and artist.
- **Matching**: by title, artist and duration. You can also import your own timed lyrics.
- **Sources on Mac**: Apple Music or Spotify, after granting Automation permission. Browser music
  works through a Chrome/Edge extension.
- **Advertised features**:
  - 31 animation styles.
  - Lyric, highlight and supporting colors, with 12 presets.
  - "Album glow": an edge light along the screen borders in colors taken from the album art. It
    has controls for brightness, width, speed, blur, color balance and particles, plus preset
    pairings.
  - Fonts and display controls.
  - Two displays, each with its own style.

## Visual feel (from the site's demo loops and the Instagram poster frame)

- **Typography**: very heavy, tightly tracked sans-serif at huge sizes. Text is lowercase, and
  shows one or two words at a time rather than whole lines.
- **Hierarchy**: the current word is largest and in the accent color. The neighbouring words are
  smaller, in a supporting color, and stacked above or below.
- **Motion**: words scale, tilt, slide or snap in on the beat. The arrangement changes per word,
  so it reads like kinetic typography in a music video rather than karaoke subtitles.
- **Placement**: centred on the screen, big enough to read across the room.
- **Blending**: a blurred, grainy glow in the album's colors frames the screen edges and fades
  to dark in the middle, so the words sit inside a halo instead of on a hard panel.

## What Marble's lyrics feature will and won't include

Marble is a monochrome (V1) dithered 3D-bust wallpaper. Lyrics are a sub-feature of it, not a
separate app.

**Will include**

- Now-playing detection for Spotify and Apple Music, via AppleScript. It only polls apps that
  are already running and never launches them.
- Lyrics from the free LRCLIB API: synced LRC first, then plain text, then "No lyrics found",
  cached on disk. NetEase Cloud Music is the backup when LRCLIB has nothing or only plain text.
- An LRC parser that handles multiple timestamps per line and the `[offset:]` tag.
- A smooth sync engine: interpolated position, binary-search line lookup, and word progress
  estimated by character count. It handles seeking, pausing and track changes.
- Per-song offset of ±0.5 s steps, saved.
- Two display modes:
  - **On wallpaper**: the default. Lyrics sit on the desktop layer behind your windows, as part
    of the Marble scene.
  - **Floating**: a click-through panel above windows. A global hotkey toggles an edit mode to
    move and resize it, and the position is remembered.
- Five original styles behind a `LyricStyle` protocol: Karaoke fill, Fade-slide, Pop, Blur focus
  and Typewriter.
- Settings for font, size, weight, text color, highlight color, shadow/glow, alignment, visible
  lines (1–3) and opacity, with an optional auto color taken from the album art.
- Menu items in Marble's existing menu bar menu: show/hide, display mode, style, offset and
  settings. Launch at Login already exists.

**Won't include (for now)**

- Browser music. VoxelVerse needs an extension for this, which is out of scope here.
- Windows support, importing your own timed lyrics, and a different style per display.
- Album-glow edge lighting in color. The wallpaper is monochrome for V1, so the lyrics default to
  the wallpaper's black/white palette. Color pickers are available but off by default.
  - **Update 2026-12-10:** Marble now has its own take on edge lighting, **Edge Light**
    ([EDGE_LIGHT_PLAN.md](EDGE_LIGHT_PLAN.md)): soft light in the cover's colours, off by default.
    It's a deliberate exception to "V1 is monochrome". It shares no names, code or visuals with
    VoxelVerse (no brightness/width/particle controls, no presets).
- The private MediaRemote framework, which only an AppleScript polling approach avoids.
- Any of VoxelVerse's style names, fonts or visuals.
