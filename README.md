# Marble — interactive 3D live wallpaper for macOS

A native Swift + Metal menu bar app that turns a portrait photo into a dithered 3D bust on your
desktop. The head turns to follow your cursor, moving the mouse scatters the engraving into
particles, and clicking bare desktop sends a shockwave through it. Monochrome only for V1
(Black, White, Graphite, Silver backgrounds).

**Working on Marble?** Start with [STATUS.md](STATUS.md): what's done, what's next, and the ground rules.

Inspired by the "3D sculpture" portfolio reel (3d-sculpture-website.vercel.app). That site is a
WebGL 2.5D trick: one photo plus a depth map draped over a grid, Bayer-dithered, with a
cursor-driven particle field. Marble rebuilds the same idea natively, and generates the depth
map itself from any photo.

## Build & run

```bash
scripts/fetch-model.sh        # once: Depth Anything V2 Small, Core ML, Apache-2.0, ~50 MB
scripts/build-app.sh --run    # builds, signs and installs ~/Applications/Marble.app
scripts/package.sh            # a release: dist/Marble-<version>.zip, .zip.sig and .dmg (live app keeps running)
scripts/test-update.sh        # end-to-end test of updating, on throwaway copies
```

The menu bar icon shows Marble's version, **Settings… (⌘,)** and Quit. Settings
(`SettingsWindow.swift`) is visual:

- **Wallpaper**: a live preview using the real renderer (the head follows your mouse, and a click
  sends a bounce); a photo grid (drop a photo on the preview to add it; right-click a photo you
  added to delete it, or manage them all under "Your Photos"; deleted photos go to the Trash with
  their `.bust` 3D model if they have one, and
  if it was on the wallpaper Marble goes back to Tim Wired); picture tiles for
  Background, Size, Position and Click Bounce; Pause, Launch at Login, Frame Rate and the
  static backup wallpaper; and **Restore Original Wallpaper**, which turns Marble off and puts back
  the desktop picture you had before it (other Spaces switch back as you visit them; turn Marble
  back on there).
- **Lyrics** sit on the wallpaper, in a column beside the bust, and move in one of 17 ways
  (Settings › Lyrics › Motion: a menu in two groups, Words and Scenes, with ◀ ▶ buttons to step
  through them and a line about each). **Glow** (the default; `GlowStyle`, motion in
  `LyricsCore/GlowWords.swift`): each word is hidden until it is sung, then flies into its place
  from a little off to the side, lands a little bigger and glowing in the cover's most vivid
  colour, and settles to the ink with a fading afterglow; words have small fixed nudges and tilts,
  the line is set in a serif (New York, or Songti for Chinese and Japanese), floats gently, and
  grows, blurs and fades when the next line starts. The idea comes from folia-major's Luminous
  style, used only as a look reference. **Ink** (`InkStyle`, drawn with Metal by `InkRenderer`;
  timing and layouts in `LyricsCore/InkWords.swift`): each word condenses out of a soft blot of
  ink as it's sung, in the cover's colour, then settles to the ink. A line is set like a poster
  (rows stretched to one width, stairs, one big key word, or scattered; Chinese and Japanese in
  rows or stairs), its edges break into halftone dots with a little grain, everything drifts in a
  slow flow that moves 8 times a second. On some sung words two ink balls fly in and collide: a
  ring spreads and fragments spiral out. In full screen the camera cuts on sung words between
  framings (the whole line, close on a word, following the words, stepped back) and creeps in
  slowly within a shot; a new shot glides in from the last one's framing (motion in
  `LyricsCore/InkMotion.swift`). A line breaks into dots as the next one gathers, quickly or
  slowly. Near the view's edges solid ink breaks into dots that thin out at random, so a close-up's
  letters dissolve there instead of being cut off. The idea comes from folia-major's Metaphor
  style, used only as a look reference. **Focus Fill**
  (`FocusFillStyle`): the current line is large and fills word by word, the previous and next lines
  sit small above and below, and the column glides up on each new line. The other motions
  (`Lyrics/Motions/`, drawn with SwiftUI `Canvas`; shared pieces in `MotionKit.swift`) are
  Marble's own takes on more folia-major styles, looked at only. Words: **Quiet** (one line held
  still, a short cross-fade), **Lean** (phrases slide in one under another and lean into italics),
  **Shout** (`ShoutWords.swift`: one or two words at a time, huge and heavy in the middle; the
  last chunk floats up small, the next waits below),
  **Steps** (phrases walk down a staircase of guide lines through cloud), **Drift** (letters land
  as they're sung, then drift away), **Orbit** (the lyrics run along a tilted ring that turns
  smoothly with the singing, the word being sung at the front: it follows each word's timing,
  softened over about a second, and glides on into the next line instead of jumping; each letter sits its own drawn width from the next all the way round, and a word
  turns to read the far side's way as a whole), **Layers** (a page of lines with a big faint copy behind; the camera drifts to
  the line being sung). Scenes: **Paint** (fields of the cover's colours, solid, dotted or
  striped, rearrange round a poster-set line; words crossing a field show in its opposite colour),
  **Beam** (a spotlight follows the word being sung, with haze and dust), **Fog** (a city out of
  focus behind drifting fog and rain; each word is traced in a fine line, then fills in),
  **Verse** (a page of poetry with a frame, rules and a huge hollow first letter; Chinese and
  Japanese in columns), **Clock** (the cover in a clock face whose hand steps a word at a time, a
  pendulum on the beat), **Poster** (an album page: cover, a rail of lines, bars on the beat),
  **Dot Matrix** (each line lit on a board of dots in space, seen from a new angle each line). The
  beat comes from Edge Light's listener when it's on, else each sung word gives a small kick; the
  cover picture and colours come from the cover lookup. **Full screen** sets any
  motion large in the middle of
  the screen instead, and the bust fades away while a song with lyrics plays (it comes back when
  the words fade on pause, or when a song has none). The tab previews the motion with an invented
  demo song in a small copy of the screen (`PreviewStill` renders a still of the wallpaper for
  it): the bust with the lyrics in their column, or for full screen the lyrics large with no bust.
  It has Show lyrics, Motion, Full screen, timing and the bust bounce. The older styles remain for
  `--lyrics-snapshot --style` and as a base for more motions later. Lyrics fade away after 5 s
  of pause. Lyrics come from LRCLIB; when it has none (or only unsynced text), the
  **Backup lyrics** switch (on by default) asks NetEase Cloud Music (`LyricsCore/NetEase.swift`)
  with the title and artist, keeping only a song whose title and length match. Its credit lines
  (作词, 作曲 …) and 【…】 notices are dropped. For Chinese, Japanese and Korean songs NetEase is
  asked even when LRCLIB has lyrics, and its word-by-word lyrics (each word timed) are used when
  it has them. **Line up by listening** (on by default) listens to
  the player while lyrics show, measuring only how much singing there is, and fine-tunes the
  lyrics to match (by up to 2 s): a check every second until 5 agree, then every 30 s for 5 more,
  then that song is done.
  Your own −0.5 s / +0.5 s nudge wins.
- **Songs**: Draw a Song and the globe (see below): the Familiar ↔ New mix, whose charts, reading
  the library again, remembering listening (with Forget), Accessibility for starting chart songs
  in the background, and the shortcut (both ⌘ keys).
- **About**: version and updates (see below), photo, model, GPU, shortcuts and credits.

The preview only draws while you can see it.

## Draw a Song (`Sources/Marble/SongPick`, `Sources/SongPickCore`)

**Draw a Song…** in the menu bar menu (or left ⌘ and right ⌘ held together, anywhere:
`CommandChord`, which looks only at the modifier keys and needs Accessibility in other apps;
let one go and press it again, or both again, to close it) is the one way in: a dotted globe in
the middle of the wallpaper (`GlobeStage`: a see-through window just above the desktop icons and
under every other window, since the wallpaper's own window can't take clicks; over the windows
when they cover where it goes). It turns by itself; drag it, point at a country for its name,
and then:
- **click a country** for a song from its top 100: the globe turns to it, drops a pin, dives in
  and the song starts as it does;
- **Random country** (with a die, `Die` in `Toys.swift`: a small cube drawn in 3D, lit and in
  perspective, that leaps out of the button and rolls over onto another face, bouncing, when the
  pointer comes onto it) spins it twice round first, slowly at first, rapid, then a long slowing
  down (the name under it flicking through the countries passing the middle), and lands on a random country with
  an Apple Music chart;
- **For you** (with `Sparkle`: a four-pointed star cut like a gem, in 3D, in a turning
  blue-violet-rose gradient, rocking gently; on hover it spins twice round, wobbling and swelling,
  as two little ones circle it) draws from your habits (the pools below) first, the globe turning
  on meanwhile ("Looking at what you play…"), then turns to where that song is from
  (`SongOrigin`, worked out on the Mac from the genre and the writing: J-Pop or kana → Japan,
  K-Pop or Hangul → Korea, Cantopop → Hong Kong, traditional Chinese → Taiwan, simplified →
  China, Thai, Vietnamese…; a song from your chart, or one that doesn't tell, → your own
  country).

After that song comes another from the same country (or For you), and so on, until you close the
song bar or play something else in Music. A click outside the globe, **Cancel** (red words,
light grey behind them under the pointer) or Esc closes it. The buttons work by hand only (no
keyboard focus); they spring in one after another, rise a little under the pointer and dip when
pressed. On a Force Touch trackpad, with a finger on it, the globe ticks as countries pass the
middle (the spin, or dragging it) and bumps as it lands, and each button ticks as the pointer
comes onto it (`Haptic`). Countries without a chart are dim. The show lasts about 7 s for a
random country and 4 s for one you clicked, without the dive with Reduce Motion on. The globe then fades back into the wallpaper and the **song bar** (`SongBar`) shows
at the bottom of the wallpaper: the cover, the song and why it was drawn ("#3 in Taiwan right
now", "Played 25 times · not since March"), pause, next (another from the same place), the globe
and close. A click on the song opens it in Music. It fades in (0.4 s) as each song starts and
out (0.6 s) 3 s later (not while the pointer is on it: then 3 s after it leaves), and comes back
with the next song, or with the globe for its controls. When windows covered the
globe it floats over them first. While a drawn song plays it looks each second at how much is
left (`MusicScripts.spot`), gets the next song ready 25 s before the end and starts it at the end.

The pick comes from four pools (`SongPicker`), mixed by Settings › Songs' Familiar ↔ New slider:
**favourites** (played a lot lately, favourited or rated highly), **rediscover** (once played a
lot, not for two months), the country's **chart** (Apple's free most-played feed, up to 100
songs; artists you love climb it) and **new by your artists** (iTunes Search songs by the artists
you play most that aren't in your library or your listening). Songs heard or drawn in the last
6 hours, and songs skipped again and again, sit out.

What it knows, kept in `Application Support/Marble/Songs` on this Mac only:
- the Music library (`MusicScripts.library`: one AppleScript request per property for every
  checked song; disliked and unplayable songs left out), read again on a draw when older than
  12 hours. Music is opened in the background for it if needed.
- the listening log (`ListeningRecorder`): how long each song really played in Music or Spotify,
  from the players' "playback changed" notices, pauses left out. It catches Apple Music songs
  streamed without being added to the library.
- the chart and artist songs, cached for 6 hours and 3 days.

A country's chart is drawn on its own, loved
artists weighing more, and songs you already own play straight away. The map is Natural
Earth's 1:110m countries (public domain): `tools/worldmap/make_worldmap.py` turns it into 20,000
evenly spread dots (5,768 on land, each with its country, plus a ring for small places such as
Hong Kong and Singapore) and checks which countries have a chart (155 of 183 on 2026-12-18);
`Sources/SongPickCore/Globe.swift` projects them.

A library song plays straight away (`play` by persistent ID). Apple lets apps start other Apple
Music songs only with MusicKit, which needs the paid Developer Program, so Marble does what a
person would (`MusicUIPlayer`, with Accessibility allowed in Settings › Songs): opens the song's
page in Music without bringing Music forward (its window may be on another Space; the main window
is still reachable), selects the song's row (Music's own `detailsScroller`/`trackTable`
identifiers; the row Music selects for the link, else by title or track number,
`MusicPage.row`) and presses its Play button. On the globe, the page is opened while the globe
spins and Play is pressed as it dives in. Without the permission, or if Music changes, the song
opens on its page in Music (`music://music.apple.com/…`) to press play. Apple is sent only the country code and the names of your most-played artists.

## Updates (`Updater.swift`, `UpdateController.swift`, `Sources/UpdateCore`)

Marble updates itself from the latest release on GitHub (plan: [UPDATE_PLAN.md](UPDATE_PLAN.md)).
It checks a minute after launch and then once a day, asking only
`api.github.com/repos/Tiger0821/Marble/releases/latest`. Settings › About shows what it found,
with **Check for Updates…** and an **Automatically update** checkbox (on by default):

- On: a new version is downloaded, checked and installed while you're away (no input for 10
  minutes, or the screens asleep; never while a bust is being built or Settings is open). Marble
  then reopens, and its menu says "Updated to …" for a few days.
- Off: the menu bar icon gets a dot and the menu says "Update to …"; nothing installs until you
  click **Install and Relaunch**.

Before a download replaces anything: its size must match the release, its Ed25519 signature
(Sparkle's format) must match `MarbleUpdatePublicKey` in Info.plist, and the unzipped app must be
Marble, a higher build, fine for this macOS, and code-signed by the same Apple team as the copy
that's running. Then the new Marble.app is swapped in (`FileManager.replaceItemAt`), any
quarantine flag is cleared (Marble's own checks stand in for Gatekeeper's) and it's opened as a new
instance, which quits the old one. The static backup wallpaper covers the moment in between.
Settings and permissions stay, since the bundle id, path and certificate don't change.

A release is made with `scripts/package.sh`: it refuses an ad hoc build, signs the zip with the
key in your login Keychain ("Marble update signing key"), checks that signature against the app's
public key, and prints the `gh release create` command for the zip, its `.sig` and the DMG.
Publishing stays a step you run. Lose the key and installed copies can't take updates until
they're reinstalled by hand, so keep a backup.

The first install from GitHub is by hand. Releases are signed with an Apple Development
certificate, not notarized, so macOS blocks the first launch of a downloaded copy: allow it in
System Settings › Privacy & Security › Open Anyway. Updates don't ask again.

## How a photo becomes a bust (`ReliefBuilder.swift`)

1. **Cut-out**: Vision person segmentation (transparent PNGs use their own alpha).
2. **Framing**: Vision face landmarks crop the image to head-and-shoulders and set the head pivot.
3. **Depth**: Depth Anything V2 (Core ML, on-device) gives relative depth. It is blended with a
   Poisson "balloon" inflation of the silhouette so the edges round off instead of ending in cliffs.
4. **Detail and normals**: high-frequency shading adds hair and skin texture; normals drive relighting.
5. **Real 3D model (optional)**: if `<photo>.bust` sits next to the photo, Marble draws that mesh
   instead of the relief. Head-on it shows exactly the photo; turned, it has real ears, sides and
   shoulders, and surfaces the photo never saw get sculpted shading. `Photos/tim-wired.bust` was made with
   free tools (Hunyuan3D-2mini on the Mac GPU, then Blender cleanup, then a silhouette fit; see
   `tools/3d/README.md`). Delete it to go back to the 2.5D relief.

## Static backup wallpaper (`StaticBackdrop.swift`)

Marble renders a still of the wallpaper (head at rest, exact pixel size of each screen) and sets
it as the real macOS desktop picture on every screen. Marble's window covers it while running, so
if Marble quits, crashes, is still loading, or can't get a GPU, Tim is still on screen. Stills are
re-rendered when the photo, colour, size or position changes, and re-applied on every Space
you visit. The app also bundles a still (`Backdrop.png`) for the very first run. Your own
wallpaper is remembered; turning off **Static backup wallpaper** in Settings puts it back. Stills
live in `~/Library/Application Support/Marble/Backdrop/`.

## Rendering (`Shaders.swift`, three passes per frame)

1. **Scene**: the depth map displaces a 360-row grid mesh, rotated toward the cursor (head fully,
   shoulders partly), relit by how far each surface turned. Over-stretched edges fade out.
2. **Field**: a low-res ping-pong texture records the cursor's wake (energy + direction) and decays.
3. **Composite**: 4×4 Bayer dither of the scene; where the field is active, pixels become displaced,
   streaming particles. Each particle keeps a fixed identity and drifts smoothly, so the wake and
   click bounces never re-randomize from frame to frame (no static under fast clicking). Up to 8
   click rings run at once; very fast clicks are rate-limited and slightly softer.

Battery: rendering pauses when the desktop is covered, the screen sleeps, or you switch users,
and drops to half frame rate when idle.

## Debug tools

```bash
.build/release/Marble --dump-relief Photos/tim-wired.png /tmp/relief    # depth/mask/normal PNGs
.build/release/Marble --backdrop /tmp/still.png --photo Photos/tim-wired.png   # the backup still
.build/release/Marble --snapshot /tmp/frame.png --mouse 0.9,0.2 --swipe --click --palette white
.build/release/Marble --snapshot /tmp/f.png --clicks 12 --frames 8   # consecutive frames, for flicker
.build/release/Marble --snapshot /tmp/l.png --edge-light --lyrics-at 12.3   # edge light + demo lyrics
.build/release/Marble --snapshot /tmp/g.png --lyrics-at 13.7 --style glow   # Glow beside the bust
.build/release/Marble --snapshot /tmp/F.png --edge-light --lyrics-at 13.7 --full-screen   # full screen
.build/release/Marble --lyrics-preview /tmp/p.png --at 13.7 [--full-screen]   # the Lyrics tab's preview
.build/release/Marble --lyrics-snapshot /tmp/g.png --style glow --at 11.2,12.4 --bench 120   # Glow frames, and ms a frame
.build/release/Marble --snapshot /tmp/i.png --full-screen --style ink --edge-light --lyrics-at 13   # Ink, full screen
.build/release/Marble --lyrics-snapshot /tmp/i.png --style ink --full-screen --size 1332x748 --at 11,13.5 --bench 90   # Ink frames; ms a frame
.build/release/Marble --cover-colors cover.png    # the edge light's colours for a picture
.build/release/Marble --beats song.wav --summary   # the beats the edge light would bounce to, and the tempo
~/Applications/Marble.app/Contents/MacOS/Marble --listen   # beats heard from Music/Spotify as they play (asks for audio permission once)
.build/release/Marble --voice song.m4a                 # how much singing is heard, every half second
.build/release/Marble --align song.m4a "Artist" "Title" --shift 2   # lyrics moved 2 s late: does listening put them back?
```

Draw a Song tools (none talk to Music):

```bash
.build/release/Marble --wall-stage /tmp/g.png --hover jp --keep     # the globe to pick from
.build/release/Marble --wall-globe /tmp/w --select jp --times 2,3.9,5.4   # the show at those seconds (--for-you)
.build/release/Marble --song-bar /tmp/b.png --phase playing        # the song bar (drawing, playing, note)
.build/release/Marble --wall-stage /tmp/s.png --hop 0.2 --star 0.3 --cancel-hover   # the die mid-roll, the star mid-spin
.build/release/Marble --songs-settings /tmp/s.png              # Settings › Songs, rendered offscreen
.build/release/Marble --song-feeds tw                          # Taiwan's chart and one artist's songs: counts
```

Update tools: run them from inside an app bundle, since the updater updates the app it runs from.

```bash
Marble.app/Contents/MacOS/Marble --update-check            # what the latest GitHub release means for this copy
Marble.app/Contents/MacOS/Marble --update-install --feed file:///…/feed.json   # update this copy from a test feed
Marble.app/Contents/MacOS/Marble --update-keygen           # the release key, into the login Keychain (once)
Marble.app/Contents/MacOS/Marble --sign-update dist/Marble-1.10.zip    # a zip's signature
.build/release/Marble --update-ui-snapshot /tmp/u.png      # Settings › About's update section, every state
```

Marble opts out of macOS Game Mode (`GCSupportsGameMode` / `LSSupportsGameMode` = false).

## Files

- `Photos/`: cleaned crops from `TimCookReference/` (bundled into the app)
- `Models/`: the downloaded Core ML depth model
- `Sources/Marble/`: the app
- `tools/worldmap/`: makes the globe's map (`Sources/SongPickCore/WorldMapData.swift`) from Natural
  Earth's countries

## Switching pictures

Switching pictures is a morph, after [obamify](https://github.com/Spu7Nix/obamify) (MIT): the old
picture is cut into tiles, each tile is paired with a place in the new picture (similar brightness,
preferably nearby), and the tiles fly there, pulled harder the longer they travel (`Morph.swift`).
Settings › "A new picture every minute" makes the wallpaper the Generate picture of the current
minute (UTC, so none ever repeats), switching with the same morph (`TimeArt.swift`).
