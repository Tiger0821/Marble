# What we're doing on Marble

_Last updated 2026-12-10. Read this first; [README.md](README.md) explains how things work.
When you start or finish something, update this file in the same commit._

## Marble in one paragraph

A macOS menu bar app (Swift + Metal) that turns a portrait photo into a dithered black-and-white
3D bust that lives on the desktop. The head follows the mouse, a click makes it bounce, and it
can show synced lyrics for the song playing in Music or Spotify. The default photo is Tim Cook
("Tim Wired"). Everything is set in a visual Settings window (⌘,).

## Where things stand

- `main` is the working version. Everything below is on it and pushed.
- Release **v1.0** (DMG + zip on GitHub) is out of date: it's from before the Settings window, the
  fixed lyrics design and deleting photos. A v1.1 can be made with `scripts/package.sh`.
- `swift test`: 47 tests, all passing.

## In progress

- Nobody yet. Put your name and the task here when you start something.

## Done recently (newest first)

- **Restore Original Wallpaper** (Settings > Wallpaper): one click hides Marble and puts back the
  desktop picture you had before it (or macOS's default if that file is gone). macOS only changes
  the current Space, so the others switch back as you visit them while Marble is in the menu bar.
  "Turn Marble Back On" is in Settings and the menu bar menu.
- **Delete your own photos**: right-click a photo you added, or use the "Your Photos" list. They go
  to the Trash with their `.bust` model; deleting the wallpaper's photo goes back to Tim Wired.
- **Settings preview** draws at the screen's resolution and scales down, so it isn't pixelated.
- **Floating lyrics**: Confirm and Cancel buttons above the panel while moving it.
- **Lyrics, one fixed design** ("Focus Fill"): the current line is large and fills word by word,
  with small, lightly blurred lines above and below. The Lyrics page in Settings is now short.
- **Settings window** (⌘,) with Wallpaper, Lyrics and About tabs; the menu bar menu only shows
  status, Settings… and Quit.
- `scripts/package.sh`: signed DMG and zip for sharing.
- **Static backup wallpaper**: a still of the bust is set as the desktop picture in case Marble stops.
- **Real 3D bust** for Tim Wired: Hunyuan3D-2mini → Blender cleanup → fitted to the photo's face
  landmarks (Apple Vision). Pipeline in `tools/3d`.

## Ideas, not started

- More lyric motions. Original designs only (see the rules below and `REFERENCE_NOTES.md`).
- A v1.1 release with the new Settings.
- A better face shape for the bust. We tried Apple's SHARP model (one photo → 3D): the face is more
  detailed, but its license is **research use only**, so it stays on one Mac. Nothing made with
  SHARP goes in this repo or in a release.

## Ground rules

- **$0 budget**: free tools and free services only.
- **V1 is monochrome**: pure black and white, dithered.
- **Public Apple APIs only**. No private frameworks (no MediaRemote). The playing song comes from
  Music and Spotify through AppleScript and their public notifications.
- **Never commit song lyrics.** Lyrics are fetched while the app runs, from LRCLIB. The demo song
  (`--lyrics-demo`) is invented for this project.
- **Lyrics look is our own.** VoxelVerse is only a reference for the general feel. Don't copy its
  code, assets, fonts, style names or branding, and don't download, decompile or work around the paid app.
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
swift test                    # LyricsCore tests
scripts/build-app.sh --run    # build, sign, install ~/Applications/Marble.app and open it
```

Signing uses your keychain's "Apple Development" certificate if you have one, else an ad hoc
signature (then macOS may ask for Automation permission again after each build).

## Where things are

| Path | What |
|---|---|
| `Sources/Marble/` | The app: `AppDelegate`, `Engine`, `Renderer`, `Shaders`, `ReliefBuilder` (photo → relief), `BustModel` (the `.bust` mesh), `SettingsWindow`, `StaticBackdrop`, `PhotoLibrary` |
| `Sources/Marble/Lyrics/` | Lyrics: now playing, controller, styles, floating panel, settings |
| `Sources/LyricsCore/` | LRC parser, timeline and LRCLIB client (covered by `Tests/LyricsCoreTests`) |
| `Photos/` | Built-in photos, and `tim-wired.bust` (the 3D model) |
| `tools/3d/` | The 3D bust pipeline (Python + Blender) |
| `scripts/` | `build-app.sh`, `package.sh`, `fetch-model.sh` |
| `LYRICS_PLAN.md`, `REFERENCE_NOTES.md` | How the lyrics feature was planned |
