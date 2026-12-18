# What we're doing on Marble

_Last updated 2026-12-18. Read this first; [README.md](README.md) explains how things work.
When you start or finish something, update this file in the same commit._

## Marble in one paragraph

A macOS menu bar app (Swift + Metal) that turns a portrait photo into a dithered black-and-white
3D bust that lives on the desktop. The head follows the mouse, a click makes it bounce, and it
can show synced lyrics for the song playing in Music or Spotify. The default photo is Tim Cook
("Tim Wired"). Everything is set in a visual Settings window (⌘,).

## Where things stand

- `main` is the working version. Everything below is on it; the newest commits aren't pushed yet.
- Release **v1.0** (DMG + zip on GitHub) is out of date: it's from before the Settings window, the
  fixed lyrics design and deleting photos. The app is now 2.0.3 (build 30), published as a GitHub release: lyrics on the wallpaper
  in one of 16 motions (Glow, Ink, Focus Fill, and 13 new ones), optionally full screen, Edge Light flowing and swelling on
  the beat, Draw a Song with its globe, and updates from GitHub Releases; a signed release can be made with `scripts/package.sh`.
- `swift test`: 210 tests, all passing (143 LyricsCore, 34 UpdateCore, 33 SongPickCore).

## In progress

- **Shane: SHARP face, local only** (branch `sharp-face`, see `SHARP_PLAN.md`). Settings has a Face
  switch (With / Without SHARP) for photos with a local SHARP result in `Application Support/Marble/Busts/`:
  a bust with a SHARP face, or (for photos without a 3D bust) a SHARP depth map.
  `tools/3d/sharp_photo.sh <photo>` makes either one.
  First result on Tim Wired: the 3D shape is clearly closer to the photo, but in the dithered wallpaper
  the difference is small. Merged into `main` on 2026-12-10, and Marble now makes each photo's SHARP
  version by itself on a Mac with SHARP set up (see Done recently).
- **Updates: Marble updates itself** (plan in `UPDATE_PLAN.md`; merged into `main` on 2026-12-17,
  first installed in 1.10). The user asked for 自動推送更新. Marble checks the latest GitHub
  release a minute after launch and then daily. With Settings › About › Automatically update on
  (the default) it downloads a new version, checks it (the zip's Ed25519 signature against
  `MarbleUpdatePublicKey` in Info.plist; the app's bundle id, a higher build, and a code signature
  from the same Apple team), swaps it in while you're away and reopens. Off: a dot on the menu bar
  icon and "Update to …". Our own updater, not Sparkle (Marble never quits, and has no
  third-party code). `scripts/package.sh` now also writes `Marble-<v>.zip.sig`, signed with the key
  in the login Keychain ("Marble update signing key"), and prints the `gh release create` command
  without running it. `scripts/test-update.sh` runs it all on throwaway copies. In the installed
  1.10 the daily check ran and found it up to date (the latest release is still v1.0). For users
  to get a new version this way, it has to be published as a GitHub release (`scripts/package.sh`,
  then the `gh release create` it prints). v1.0 has no updater, so the first release with it has to
  be installed by hand once.

## Done recently (newest first)

- **Shout, big centred lyrics** (`Motions/ShoutWords.swift`, plan in `BIG_LYRICS_PLAN.md`). One or two words at a time, huge and heavy in the middle of the lyrics' space (the whole screen in full screen); the previous chunk floats up small, the next waits below; each chunk snaps in and kicks on the beat. Chunking is `ShoutChunks` (7 tests). Checked with snapshots only; not yet seen moving or with a live song.
- **Orbit turns smoothly** (2.0.3). The user saw the words jump to the middle
  at each new line: the ring held still through a line, then turned to the next in 0.9 s. Now
  the front follows the point being sung (along each word as it's sung, and on across the gaps),
  softened over about a second either side, still a pure function of the time. Frame by frame
  across a line change it moves evenly; the old one stopped dead, then jumped.
- **A small fix on the updater** (2.0.3; 2.0.2 was never released). An update now only has to be Marble's app (same bundle id) with an intact code signature; it no longer has to be signed by the same Apple team as the copy running. Releases are packaged with the maintainer's certificate, which other people's copies don't share, so the old rule refused every update ("isn't signed by the same developer"). The Ed25519 signature on the zip is what proves it's ours. Copies on 2.0 and 2.0.1 still have the old check: those installed from the releases (signed with the maintainer's certificate) update as before, but copies built and signed elsewhere need one manual install of 2.0.3.
- **Orbit's letters no longer pile up** (2.0.1). A friend's copy showed words squashed together
  at the ends of the ring. Orbit turned a fixed angle per letter, but the ring's ends are much
  shorter on screen per degree than its front, and letters there are drawn about half size, so
  they overlapped by about a third. Letters are now spaced by the ring's on-screen length there
  over their drawn size, sit on the track along their own up, and a word turns to read the far
  side's way as a whole (no lone first letter facing the other way). Checked with frames of the
  demo song, full screen and column size.
- **For you lands where its song is from; a higher die; a plain fade for the bar** (1.16.2). The
  user saw For you always land on the USA while playing Chinese and Japanese songs. For you now
  draws first (the globe turning on, saying what it's at), then turns to the song's country
  (`SongOrigin`: genre and writing, tested; chart songs and ones that don't tell go to the
  user's own country). The die leaps out of its button. The genie into the Dock is gone at the
  user's asking: the bar fades in over 0.4 s and out over 0.6 s.
- **The die rolls, the star is 2.5D too** (1.16.1). The user asked for the die to really roll and
  for For you's star in the same 2.5D style, moving wildly on hover. `Toys.swift` draws small
  solids in 3D (turned by a quaternion, lit, a little perspective, back faces left out): the die
  (pips on each face, 1 in red, opposite faces adding to 7) tumbles over two axes and lands square
  on another face (`DieRoll`); the star is a four-pointed gem (each point two facets) in the
  gradient, rocking gently, and on hover spins twice round, wobbling and swelling, with two little
  ones circling it.
- **The globe's buttons and the bar, reworked** (1.16). The user asked for: one die in 2.5D on
  Random country that bounces wildly on hover (`Die`: an isometric cube with 1, 2 and 3 pips,
  three bounces with a spin, a flip and a squash), the gradient on For you's icon only (the
  button back to the plain dark one), Cancel as red words only with light grey behind them on
  hover, motion on the buttons (they spring in one by one, rise under the pointer, dip when
  pressed; For you's sparkles twist), the spin slow → rapid → slow (`Globe.Spin.at`, tested; the
  random show is 0.4 s longer), and the song bar to go 3 s after each song, on the wallpaper or
  over windows, into the Dock like the genie (`GenieView`, our own: a picture of the bar in thin
  strips along a curve, sliding behind the Dock and fading). The bar also shows with the globe,
  for its controls. Not tried live yet.
- **Both ⌘ keys close the globe too** (1.15.4). The user asked to close it by letting go of one
  ⌘ and pressing it again while holding the other: `CommandChord` now fires each time the
  second ⌘ goes down (not only after both are let go), and the globe toggles.
- **The globe: always plays on, red Cancel, gradient For you, trackpad ticks** (1.15.3). The user
  asked to drop the Keep playing switch (it should always keep playing), to put Close in its
  place as a red Cancel, to colour For you like Gemini's blue-violet-rose (our own slowly turning
  gradient with a glow, `GlowPill`), and for haptic feedback while the globe spins and on button
  hover. Songs now always go on from the same place until the bar is closed or the user plays
  something else (the setting and the bar's repeat button are gone). `Haptic` taps a Force Touch
  trackpad (at most every 45 ms): as countries pass the middle in the spin or a drag, a bump as
  the show lands, and as the pointer comes onto each globe or bar button. Not felt live yet.
- **The globe's buttons by hand only** (1.15.2). The user didn't want the blue focus ring Tab
  puts on Random country: the globe's and the bar's buttons are no longer focusable, so Tab and
  Space do nothing; Esc still closes the globe. On 1.15.1 the both-⌘ shortcut worked live.
- **Draw a Song's shortcut: both ⌘ keys** (1.15.1). The user asked for ⌥⌘D; macOS already uses
  it to hide the Dock, so they chose left ⌘ + right ⌘ held together instead. `CommandChord`
  (SongPickCore, tested) reads only the modifier flags (the left and right ⌘ bits); a flagsChanged
  monitor (`CommandChordMonitor`) feeds it, in other apps only with Accessibility allowed, set up
  again once it is. ⌃⌥⌘D and the Carbon `HotKey` are gone. The menu item shows it as a subtitle.
  Not tried live yet.
- **Draw a Song: one globe, a song bar, Keep playing** (1.15). The user asked to merge Draw a
  Song, Spin the Globe and Choose a Country… into one, with the globe on the wallpaper to pick on
  the map, draw from a random country, or keep listening to a country, controlled on the
  wallpaper; then to remove the pop-ups at the right and keep only the globe. Now one menu item,
  Draw a Song… (⌃⌥⌘D; ⌃⌥⌘G is gone), shows the globe in the middle of the wallpaper
  (`GlobeStage`, which also runs the show, so picking and the dive are one window) with Random
  country, For you (your habits, as the old Draw a Song) and Keep playing. The song card and the
  globe panel at the top right are deleted (`SongCard.swift`, `GlobePanel.swift`; the globe's
  state is `GlobeModel.swift`, shared views `DrawParts.swift`). The song bar (`SongBar.swift`) sits
  at the bottom of the wallpaper with pause, next, Keep playing, the globe and close. Keep playing
  makes the next song ready 25 s before the end and starts it at the end; it stops when the user
  plays something else. When windows cover the middle of the screen the globe opens over them
  (`GlobeStage.covered`, from window places only). Not tried live yet.
- **Choose a Country on the wallpaper** (1.14.1). The user asked why the picker was still at the
  side: Choose a Country… now shows the globe in the middle of the wallpaper (`WallpaperPicker`,
  a window just above the desktop icons), drawn exactly like the show (`GlobeFrame`,
  `GlobeLayout`), so a click hands over without a jump. The panel is only for when the wallpaper
  is covered (now judged by the window's occlusion, `primaryOnScreen`, not by whether it
  animates). On 1.14 the user's first ⌃⌥⌘G worked: a chart song not in their library started in
  the background through Accessibility, with no fallback logged.

- **The globe on the wallpaper; chart songs start in the background** (1.14). The user wanted the
  globe on the wallpaper itself for a few seconds, fading into the country, the song just playing
  (Music not shown), the card gone 4 s after, and a click on it opening the song in Music.
  ⌃⌥⌘G now spins the globe on the wallpaper (`WallpaperGlobe`); Choose a Country… is the old
  panel, as a picker. Chart songs not in the library start through Accessibility
  (`MusicUIPlayer`): found and read on the user's Mac (Music full screen on another Space; the
  link's row comes selected, or selecting a row shows its Play button), but pressing Play wasn't
  tried here (auto mode blocked starting music), so the first real draw is the test. Falls back
  to opening the page. The Threads video still couldn't be seen (429), so the look is ours.

- **Draw a Song: the globe** (1.13). The user asked for the post's globe, to choose a country by
  hand and to randomise it. Draw from the World… (⌃⌥⌘G) shows a dotted globe that turns by itself;
  drag it, click a country to get a song from its Apple Music top 100, or Random country to spin it
  and land on one. Countries without a chart are dim. The map is Natural Earth's 1:110m countries
  (public domain; the 215 KB zip downloaded from naciscdn.org with the user's OK, turned into dots
  by `tools/worldmap/make_worldmap.py`; the zip isn't in the repo). A frame takes about 2 ms. The
  panels track the pointer and take the first click while another app is in front (AppKit
  tracking areas), but haven't been tried by hand yet. 1.12 on the user's Mac read their library
  (2,704 songs) on the first draw.

- **Draw a Song** (1.12). The user pointed at a Threads post (it wouldn't load: Threads refuses
  automated visits) about drawing songs at random to play in Apple Music, from your listening
  habits and your country's top songs. Our own version: ⌃⌥⌘D or the menu bar's Draw a Song spins a
  reel on a small card and starts one song in Music, picked from favourites, songs to rediscover,
  the country's Apple Music chart and new songs by the artists you play most, mixed by a
  Familiar ↔ New slider (Settings › Songs). Library songs play straight away through AppleScript;
  catalogue songs open on their page in Music (playing them by themselves needs MusicKit, which
  needs the paid developer program, so it's not used). All free: Apple's chart feed and iTunes
  Search, no keys. A listening log from the players' notices catches songs streamed but never
  added. Picking logic in `Sources/SongPickCore` (tested with invented songs); the app side in
  `Sources/Marble/SongPick`; see README › Draw a Song. Not yet tried on the user's Music library:
  the first real draw will ask nothing new (Marble already has Automation access to Music), but
  whether a catalogue song starts playing by itself after opening is still to be seen.

- **Motions: no flicker, no cut edges** (1.11.1). The user saw Layers flicker and lines sliced
  off at the edge (割裂). A scan renders 0.5 s at 60 fps across two line changes and flags a frame
  that jumps while its neighbours don't (`--lyrics-snapshot --at` with 60 times a second); Drift,
  Layers, Paint, Beam, Fog, Verse, Clock and Poster all popped when a line changed. Now every change
  glides: the old line fades from exactly how it looked while the new one fades in; Layers fills
  the sung part from the left on the line as set (no re-layout when a line becomes current) and its
  camera moves gently; Poster's lines keep their row breaks and grow or shrink between places;
  Beam's light, Fog's rain and light, and Paint's field prints blend between lines. All the drawn
  motions fade out at their edges (`SoftEdges`), go without the halo in full screen, and the drawn
  song time never steps back by a small clock correction (`LyricsModel.displayTime`). Paint lays a
  line out once (28 → 8 ms a frame in Japanese). Chinese and Japanese phrases break at the line's
  spaces.

- **13 new lyric motions** (`Sources/Marble/Lyrics/Motions/`), Marble's own takes on folia-major
  styles (AGPL-3.0, looked at only; nothing copied, our own names). Words: Quiet, Lean, Steps,
  Drift, Orbit, Layers. Scenes: Paint, Beam, Fog, Verse, Clock, Poster, Dot Matrix (see README).
  Each is a SwiftUI `Canvas`, 1.3–6.4 ms a frame in full screen offscreen at 2× in a release build
  (Glow: 4.0). Shared pieces in `MotionKit.swift`: the heard beat (`LyricsBeat`, from Edge Light's
  listener; else a kick on each sung word, `LyricContext.pulse`), the cover picture
  (`LyricsArtwork`, now decoded up to 512 px) and colours (`LyricsAppearance.colors`), text as
  dots (`DotText`) and as outlines (`TextOutline`), and a pacing for scenes that never rest
  (`LyricMotion.always`). The Motion picker is now a grouped menu with ◀ ▶ buttons and a line about
  each motion: the Settings window is a fixed size, and 16 tiles wouldn't fit. The user asked for
  batches A and B first; batch C (Fireworks, Chat, Pixel, Town) is left for later.
- **Ink: no hard edges.** The user saw a close-up's letters sliced off by the view's edge. Now
  solid ink breaks into dots along a rough line near the edges and the dots thin out at random, so
  letters dissolve there. Also: a new shot glides in (0.45 s) instead of jumping, and a "cut"
  handover is now a quick spread into dots instead of vanishing at once.

- **Ink, stage 2: movement** (`LyricsCore/InkMotion.swift`). In full screen each line is filmed in
  shots: it opens on the whole line (now and then stepped back), then cuts, always on a word as
  it's sung, to a close-up of that word, a shot that glides to each word as it's sung, or back
  out; no shot under 1.1 s, none over 2.4 s while words are left. Within a shot the camera creeps
  in (at most 5% over 5 s) and drifts a little. In the column a line is one steady wide shot. On
  some sung words (held at least a quarter second, never two within 0.9 s) two ink balls fly in
  from opposite sides and meet in the word's middle as it's sung; a thin ring spreads and breaks
  into dots, and fragments spiral slowly out and fade. Nothing drips. A line gives way to the next
  either with a hard cut or by breaking into dots (always the latter into a break). The balls are
  drawn into the same ink as the letters, so they get the same dots and grain. Release build: about
  1.1 ms a frame in full screen on screen, GPU included (0.5 in the column); setting a line takes
  about 33 ms, done in the background for the next line. Left out: collisions on the beat (the beat
  only reaches Edge Light for now).
- **Ink, stage 1** (`LyricsCore/InkWords.swift`, `Lyrics/InkRenderer.swift`, `Lyrics/InkStyle.swift`):
  a third Motion choice. Our own take on folia-major's Metaphor style (AGPL-3.0, looked at only;
  nothing copied). Each word is hidden until it's sung, gathers as a soft blot of ink just before,
  and sharpens into letters in about half a second, in the cover's colour, which fades back to the
  ink. Each line gets a poster layout fixed by its index (rows stretched to one width, stairs, a big
  key word with the rest small around it, or a scatter; Chinese and Japanese only rows or stairs),
  sized to fill the space. Drawn with Metal in two passes: the words' ink (letters plus a wide blot,
  from a glyph atlas built per line, the next line ahead of time in the background) adds up in a
  float image, then a pass turns it into solid ink above a rough threshold, halftone dots below it,
  pinholes and specks of grain, all moved by a slow flow stepping 8 times a second. A line breaks
  into dots and fades as the next one gathers. New York Light (Songti for Chinese and Japanese).
  The paper is transparent, so it sits on the wallpaper, or on its background in full screen; the
  preview shows it, and the snapshot tools render it offscreen.
- **The Lyrics preview is a small copy of the screen**, so column and full screen look clearly
  different. It shows a still of the real wallpaper (your picture, palette, size and position,
  rendered once in the background by `PreviewStill`) with the lyrics in their column beside the
  bust, at the column's real place and scale; with Full screen on, the bust is gone and the lyrics
  are large in the middle, and the corner says "Preview · Full screen". `--lyrics-preview` renders
  it from the command line. Version 1.9.2.
- **Full-screen lyrics** (Settings › Lyrics › Full screen, off by default). Either motion is set
  large (about 6% of the screen's height) and centred in the middle of the whole screen, and the
  bust fades away while a song with lyrics plays, so with Edge Light it looks like the Settings
  preview. The bust comes back when the words fade on pause, or when a song has no lyrics. While
  it's hidden the bust stops drawing. Notes like "No lyrics found" are left out in full screen. The
  preview shows a small copy of the screen when it's on; `--snapshot … --full-screen` renders it.
  Version 1.9.1.
- **Glow, and no more Floating or Big Words** (`LyricsCore/GlowWords.swift`, `Lyrics/GlowStyle.swift`).
  The user asked to drop Floating and Big Words and take lyric motions from
  [folia-major](https://github.com/chthollyphile/folia-major) instead, starting with its Luminous
  style. folia-major is AGPL-3.0, so nothing is copied: Glow is Marble's own, written from what
  Luminous looks like. Each word is hidden until it is sung, then flies into its place from a little
  off to the side (half size, tilted, soft) and lands a little bigger, glowing in the cover's most
  vivid colour; once sung it settles to the ink with a fading afterglow and keeps tilting slightly.
  Words have small fixed nudges, tilts and sizes; the line is set in a serif (New York, or Songti
  for Chinese and Japanese), centred in the column beside the bust, floats gently, and grows,
  blurs and fades when the next line starts. A sung word grows to the right, into the room of the
  next word, so neighbours never touch. Settings › Lyrics now has a Motion picker (Glow, the
  default, or Focus Fill) instead of the Where tiles; old Floating and Big Words settings fall back
  to the wallpaper. 1.7 ms a frame offscreen (Focus Fill: 2.2). Removed: the floating panel and its
  ⌃⌥⌘L shortcut, Big Words (Calm, Wild, Flight) and hiding the bust; the cover-accent helper moved
  to `CoverColors.swift`. Version 1.9.
- **Big Words Wild smoother and gentler** (merged from the lyrics session; see the end of
  `BIG_WORDS_PLAN.md`). The user found 1.8's Wild laggy and too harsh. No more full-screen blurs,
  shadow glow, flash or screen shake; words glide in from 1.6x and set off early so they still land
  on time; softer squash, beat and letter moves; the last word drifts off and fades from its first
  moment. Merged into main, not installed.
- **Words inside a line follow the singing** (`LyricTimeline.singing`): for lyrics without word
  times, a line's words used to be spread at 9 characters a second, so a 10-character Chinese line
  sung over 3–4 s was fully built in about a second and then sat there. Now a line is sung over
  85% of the time until the next one, between 8 and 2.5 syllables a second (a Chinese character
  is one syllable), and at least a second.
- **Big Words Wild with two colours and moving letters** (version 1.8; see
  the end of `BIG_WORDS_PLAN.md`). Wild now keeps to two colours per song taken from the cover,
  draws each letter on its own so words land with a wave, an arc or a tall stretch, changes typeface
  (sans, serif, rounded) line by line, and is zoomed out a little so words stay whole. Also checked
  Wild and Flight with NetEase's word-by-word timing on invented Chinese lines (`--lrc <file>` for
  snapshots): fast characters land together, a word that is only a space never lands alone. Checked
  with snapshots and a demo clip; not yet seen live.

- **Word-by-word Chinese lyrics from NetEase**: NetEase has its own word-by-word lyrics (逐字, the
  `yrc` field) for many songs, timed far more closely than the line-by-line ones listeners upload
  (on one song the line timing was about 0.6 s early and uneven). Marble now asks for them and
  turns them into enhanced LRC (`<mm:ss.xxx>` word tags), so every word has its own time and Big
  Words builds each word as it's sung. For a song with a Chinese, Japanese or Korean title or
  artist, NetEase is now asked even when LRCLIB has line-timed lyrics, and its word-by-word
  lyrics win; line-timed NetEase lyrics never replace LRCLIB's. Answers cached before this are
  asked again once (`LRCLIBClient.backupVersion` 2). Credit lines with longer labels
  ("制作人/编曲 Producer : …") are dropped too. English songs are asked as before.
- **Big Words Flight, and Wild bigger** (version 1.7; see the end of
  `BIG_WORDS_PLAN.md`). A third Motion, Flight: a camera flies forward
  through the words laid out along a winding path; the word being sung in focus, the next few
  waiting smaller, higher and hazier ahead, passed words streaking by below; the title is the first
  stop and gaps are empty. Wild now fills the screen, slams in from 4x, shakes the screen and
  flashes the colour on landing. Checked with snapshots and demo clips; not yet seen live.
- **Line up by listening** (偷聽校正; `LyricsCore/VoiceDetector.swift`, `LyricsCore/LyricAligner.swift`):
  while a song with synced lyrics plays and the lyrics are on screen, Marble listens to Music or
  Spotify through the same audio tap as the beat bounce (now stereo). It measures only how much
  singing there is: voice-band sound in the middle of the stereo mix that has a pitch. Nothing is
  recorded, kept or sent. It compares that with when the lyric lines say someone sings (the start
  of each line) and when nobody does (the intro, breaks, long waits), from up to 90 s heard. It
  only fine-tunes: at most 2 s, and less than 60% of the usual time between lines. (At first it
  searched ±15 s and, in a fast rap song with a line every 2.9 s, moved the lyrics a whole line
  late; such old moves are undone when the song plays.) It looks 1.5 s past that limit, and a best
  match out there means "can't tell". A check every second; once 5 in a row agree within 0.3 s the
  lyrics move there, then one check every 30 s, and 5 that agree finish the song for good. A
  disagreement starts the checks again. It says nothing until 4 lines have been heard. Each song's state is remembered (`SyncStore`); nudging
  −0.5 s / +0.5 s by hand stops listening for that song, and an offset saved before this existed
  counts as set by hand. Settings › Lyrics › Line up by listening (on by default) shows what it's
  doing. Tested on the stems of a local song (the voice score follows the vocal stem, r = 0.60) and
  on a full local song with its lyrics moved by −1.4 to +1.2 s: put right exactly each time. Moved
  2.5 or 3 s, it leaves them alone; moved 5 s, it moves them 1.25 s the right way. Dev tools: `Marble --voice <file>` and
  `Marble --align <file> "Artist" "Title" --shift 2`.
- **Backup lyrics from NetEase** (`LyricsCore/NetEase.swift`): when LRCLIB has no lyrics, or only
  unsynced text, Marble asks NetEase Cloud Music with the title and artist. It only takes a song
  whose title matches (Traditional and Simplified Chinese count as the same) and whose length is
  within 3 s, by the same artist or within 1.5 s. Credit lines and 【…】 notices are dropped.
  Settings › Lyrics › Backup lyrics (on by default). NetEase's endpoints aren't an official public
  API: if they change, songs just go back to "No lyrics found". Old "not found" answers in the cache
  are looked up again once. `Marble --lyrics "Artist" "Title" [--no-backup]` checks a song.
- **No fade at the bottom, no dots in Big Words**: the bust used to thin out over the bottom 8% of
  the screen; now it runs solid to the edge (the composite's "ground" fade is gone). Big Words no
  longer shows three breathing dots in a long gap between lines: the screen just stays empty.
- **Big Words Wild, the intro title, and hiding lyrics on pause** (version 1.6; see the end of
  `BIG_WORDS_PLAN.md`). Lyrics fade away after
  5 s of pause in every mode, and Big Words gives the bust back at that moment (in 1.5 the words
  stayed over the bust). Big Words shows the song's title in the intro. A Motion choice (Calm /
  Wild) under Where: Wild slams in one word at a time from close to the camera with zoom trails,
  squashes on impact, kicks on the beat, and the next word knocks it away; colours take turns
  through the cover's. Checked with snapshots and a demo clip; not yet seen live.
- **Big Words** (version 1.5, plan in `BIG_WORDS_PLAN.md`). A third Where tile in Settings › Lyrics: the current line, huge and centred on the
  main screen, each word landing in place as it's sung, the sung word in the cover's most vivid
  colour and swelling on the beat. While a song with lyrics plays, the bust fades away behind a
  cover in the background colour and stops drawing; it comes back 1.5 s after the music stops.
  The edge light stays behind the words. Checked with snapshots and a clip of the demo song; not
  yet seen live in the app.
- **Edge Light flows like water, with a gentler beat** (version 1.4). The user found 1.3's punch too flashy. Now each beat swells the
  light softly (rises in 0.12 s, eases down, about 18% bigger at 80%, barely brighter), rolling up
  from the bottom of the screen to the top in 0.2 s. The patches travel round the edges in a slow
  current (some each way, a lap in 2–3 minutes), drawn out along the edge and wobbling.
- **Edge Light bounces on the beat** (version 1.3; plan at the end of `EDGE_LIGHT_PLAN.md`). A Bounce slider (Off … Wild,
  starts at 80%) under Settings › Lyrics › Edge light. Marble listens only to Music or Spotify, with
  Core Audio's public process taps (macOS 14.2+, one-time permission), measures only the bass
  loudness to find each kick, and throws the light bigger, brighter and further in on every beat,
  springing back between beats. The demo song and the Settings preview use a pretend beat.
  `Marble --beats <file>` and `Marble --listen` (run from the app bundle) check it. Not yet heard a
  real song: the listening has only been compile-checked and tested on made-up drum loops.
- **Edge Light** (version 1.2; plan in `EDGE_LIGHT_PLAN.md`): Settings › Lyrics › Edge light (off by
  default, needs Show lyrics) puts soft light in the playing song's cover colours along the wallpaper's
  edges. It drifts, swells as each lyric line starts, and fades out on pause. Covers come from Music or
  Spotify, else iTunes Search (artist and album only). `Marble --snapshot … --edge-light --lyrics-at 12`
  draws it with the demo song. Not yet tried with a real song's cover; the Spotify cover script hasn't run.
- **No more dark gaps with SHARP**: SHARP's depth has real cliffs (a cheek dropping to the hair
  behind it). A photo has only a few pixels on a cliff, so when the head turned they were stretched
  and thinned out, which read as a dark band down the side of the face. Learned depth is now capped
  at slope 1.5 (`ReliefBuilder.limitSlope`), so a full turn stretches nothing past where thinning starts.
- **Generated pictures sit in the middle of the screen** (Generate, A new picture every minute):
  objects are centred vertically; people still stand on the bottom edge. Position still picks
  left, centre or right.
- **Lyrics keep clear of the picture** (`PictureLayout.swift`): each picture gets a coarse outline
  of its subject; the lyrics column starts past the subject's edge, widens into the screen margin,
  and if it's still narrow tries the other side, then a little higher or lower. Only a picture that
  covers the whole screen width (a wide one at Large, Center) still sits under the lyrics.
  `Marble --snapshot … --picture large --position left` prints where the column goes.
- **Size always gives three sizes**: when Large wouldn't fit (a close-up face, a wide picture),
  Small, Medium and Large shrink together instead of all stopping at the same limit.
- **SHARP for every photo, by itself** (`SharpAuto.swift`): on a Mac with SHARP set up
  (tools/3d/README.md), Marble makes each photo's local SHARP version in the background, one at a
  time, the wallpaper's photo first. Settings › Wallpaper › Face is always shown: greyed out with
  a short reason ("Making…", "Queued", "Not made yet", "SHARP isn't set up") when the photo has
  none; the full reason is the tooltip. Released copies never run it.
- **Restore Original Wallpaper** (Settings > Wallpaper): one click hides Marble and puts back the
  desktop picture you had before it (or macOS's default if that file is gone). macOS only changes
  the current Space, so the others switch back as you visit them while Marble is in the menu bar.
  "Turn Marble Back On" is in Settings.
- **Morph between pictures** (after obamify, MIT; `Morph.swift`): tiles of the old picture fly to
  their places in the new one. Skipped with Reduce Motion. Test: `Marble --snapshot out.png --photo A
  --morph-to B --at 1 --strip 0.3`.
- **A new picture every minute** (Settings › Wallpaper): the Generate picture of the current minute,
  hashed as UTC `yyyy-MM-ddTHH:mmZ` (`TimeArt.swift`); the next one is made ~10 s early.
- **Grain option removed**: dithering is always Medium.
- **Generate a photo** (Settings › Wallpaper › Photo › Generate…, **Apply** puts it on the wallpaper
  without adding it to the photos; it's kept in `Application Support/Marble/Generated`, only the one
  on the wallpaper and the newest): type anything. Its SHA-256 sets a
  strange attractor and walks the drunken bishop (OpenSSH's randomart, 17×9 board, 2 bits per move);
  as the attractor is drawn its a and b follow the bishop (`HashArt.swift`). Depth is the bishop's
  step (S back, E front), saved beside the picture as `<photo>.depth`, so the layers separate when
  it turns. The popover shows the randomart box. `Marble --hash-art <text> <out.png>` from the CLI.
- **Delete your own photos**: right-click a photo you added, or use the "Your Photos" list. They go
  to the Trash with their `.bust` model; deleting the wallpaper's photo goes back to Tim Wired.
- **Settings preview** draws at the screen's resolution and scales down, so it isn't pixelated.
- **Floating lyrics**: Confirm and Cancel buttons above the panel while moving it.
- **Lyrics, one fixed design** ("Focus Fill"): the current line is large and fills word by word,
  with small, lightly blurred lines above and below. The Lyrics page in Settings is now short.
- **Settings window** (⌘,) with Wallpaper, Lyrics and About tabs; the menu bar menu only shows
  the version, Settings… and Quit.
- `scripts/package.sh`: signed DMG and zip for sharing.
- **Static backup wallpaper**: a still of the bust is set as the desktop picture in case Marble stops.
- **Real 3D bust** for Tim Wired: Hunyuan3D-2mini → Blender cleanup → fitted to the photo's face
  landmarks (Apple Vision). Pipeline in `tools/3d`.

## Ideas, not started

- More lyric motions: batch C (Fireworks, Chat, Pixel, Town), planned but not started. Original
  designs only (see the rules below and `REFERENCE_NOTES.md`).
- A v1.1 release with the new Settings.
- A better face shape for the bust: SHARP is being tried locally (see In progress).

## Ground rules

- **$0 budget**: free tools and free services only.
- **V1 is monochrome**: pure black and white, dithered. The exceptions take their colour from the
  song's cover: Edge Light (only when you turn it on), the sung word in Glow and Ink (the ink
  when the cover is grey), and the lyric motions that draw a scene or the cover itself.
- **Public Apple APIs only**. No private frameworks (no MediaRemote). The playing song comes from
  Music and Spotify through AppleScript and their public notifications.
- **Never commit song lyrics.** Lyrics are fetched while the app runs, from LRCLIB (NetEase Cloud
  Music as the backup). Tests use invented lines only. The demo song
  (`--lyrics-demo`) is invented for this project.
- **Lyrics look is our own.** VoxelVerse is only a reference for the general feel. Don't copy its
  code, assets, fonts, style names or branding, and don't download, decompile or work around the paid app.
- **SHARP stays local.** Apple's SHARP model is research-use only. Its weights, its `.ply` output
  and busts made from it live outside the repo (`Application Support/Marble/Busts/`). Never commit
  or release anything made with SHARP, including screenshots and backdrops.
- **Plan before big features**: write a short plan (like `LYRICS_PLAN.md`) and agree on it first.
- **Small commits**: run `swift test` before each commit, and commit each step that works.
- **Test the real app**: use `scripts/build-app.sh`, which installs `~/Applications/Marble.app`,
  then open that. Don't leave a raw `.build/` binary running: it opens its own wallpaper window on
  top of the installed one.

## Working together

- `git pull` before you start, and push small commits.
- For a bigger change, work on a branch and open a pull request.
- Keep "In progress" above current so we don't both change the same files.

## Quick start

```bash
scripts/fetch-model.sh        # once: the depth model (~50 MB, Apache-2.0)
swift test                    # LyricsCore and UpdateCore tests
scripts/build-app.sh --run    # build, sign, install ~/Applications/Marble.app and open it
```

Signing uses your keychain's "Apple Development" certificate if you have one, else an ad hoc
signature (then macOS may ask for Automation permission again after each build).

## Where things are

| Path | What |
|---|---|
| `Sources/Marble/` | The app: `AppDelegate`, `Engine`, `Renderer`, `Shaders`, `ReliefBuilder` (photo → relief), `PictureLayout` (where the picture and lyrics go), `BustModel` (the `.bust` mesh), `SettingsWindow`, `StaticBackdrop`, `PhotoLibrary` |
| `Sources/Marble/Lyrics/` | Lyrics: now playing, controller, styles (Glow, Ink, Focus Fill), settings; `Motions/` holds the other 13 motions |
| `Sources/LyricsCore/` | LRC parser, timeline, LRCLIB client and the NetEase backup (covered by `Tests/LyricsCoreTests`) |
| `Photos/` | Built-in photos, and `tim-wired.bust` (the 3D model) |
| `tools/3d/` | The 3D bust pipeline (Python + Blender) |
| `scripts/` | `build-app.sh`, `package.sh`, `fetch-model.sh` |
| `LYRICS_PLAN.md`, `REFERENCE_NOTES.md` | How the lyrics feature was planned |
