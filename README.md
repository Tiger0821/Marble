# Marble — interactive 3D live wallpaper for macOS

A native Swift + Metal menu bar app that turns a portrait photo into a dithered 3D bust on your
desktop. The head turns to follow your cursor, moving the mouse scatters the engraving into
particles, and clicking bare desktop sends a shockwave through it. Monochrome only for V1
(Black, White, Graphite, Silver backgrounds).

Inspired by the "3D sculpture" portfolio reel (3d-sculpture-website.vercel.app). That site is a
WebGL 2.5D trick: one photo plus a depth map draped over a grid, Bayer-dithered, with a
cursor-driven particle field. Marble rebuilds the idea natively, generates the depth map itself
from any photo, and goes one step further: the bust is a closed 3D volume, so it can turn
without the stretched, smeared sides a draped photo gets.

## Build & run

```bash
scripts/fetch-model.sh        # once: Depth Anything V2 Small, Core ML, Apache-2.0, ~50 MB
scripts/build-app.sh --run    # builds, signs (ad-hoc) and installs ~/Applications/Marble.app
```

Everything is in the menu bar icon: Photo, Background, Size, Position, Grain, Interaction,
Frame Rate, Pause, Launch at Login, Quit.

## How a photo becomes a bust (`ReliefBuilder.swift`)

1. **Cut-out**: Vision person segmentation (transparent PNGs use their own alpha).
2. **Framing**: Vision face landmarks crop the image to head-and-shoulders and set the head pivot.
3. **Depth**: Depth Anything V2 (Core ML, on-device) gives relative depth. It is blended with a
   Poisson "balloon" inflation of the silhouette so the edges round off instead of ending in cliffs.
4. **Detail and normals**: high-frequency shading adds hair and skin texture; normals drive relighting.

## The 3D volume (`BustMesh.swift`)

Each row of the silhouette becomes a horizontal cross-section, a ring around the body, and the
rings are stitched into one watertight mesh capped at the crown and the bottom cut.

- **Rounded base**: skull, neck and chest are ellipses sized from the row's width, at realistic
  depths in front of and behind the ear plane. The face keeps its depth down to the jaw, the neck
  base sits behind the chin, and the chest swells forward lower down.
- **Facial relief**: the depth model adds only the fine shape it is good at (nose, brow, eye
  sockets, lips, glasses) on top of the base.
- **Flaps**: ears and hair tufts, found as bumps that stick out of the outline and come back in,
  become thin flaps instead of widening the skull.
- **Shading**: at rest the bust is exactly the photo. As it turns, any surface whose photo pixels
  would be magnified on screen (the sides, under the jaw, the back) is shaded as sculpture: a
  soft local albedo lit by the key light. A form light and a rim light keep dark clothing
  readable as shoulders.

## Rendering (`Shaders.swift`, three passes per frame)

1. **Scene**: the bust mesh is turned toward the cursor (head fully, shoulders partly). Photo
   regions are relit by how far each surface turned; unseen regions are sculpted (see above).
2. **Field**: a low-res ping-pong texture records the cursor's wake (energy + direction) and decays.
3. **Composite**: 4×4 Bayer dither of the scene. Where the field is active, dots become displaced
   particles that stream along the wake. Every particle keeps a fixed identity, so motion is
   always continuous and nothing re-randomizes from frame to frame. Clicks send a smooth ripple
   (a travelling bend in the image with a faint lit crest). Rapid clicks are rate-limited and
   rings fade out fully before they're reused, so hammering the mouse never flickers.

Battery: rendering pauses when the desktop is covered, the screen sleeps, or you switch users,
and drops to half frame rate when idle.

## Debug tools

```bash
.build/release/Marble --dump-relief Photos/tim-wired.png /tmp/relief    # depth/mask/normal PNGs
.build/release/Marble --snapshot /tmp/frame.png --mouse 0.9,0.2 --swipe --click --palette white
.build/release/Marble --snapshot /tmp/f.png --clicks 12 --frames 8   # consecutive frames, for flicker
MARBLE_DEBUG=seen .build/release/Marble --snapshot /tmp/seen.png     # white = photo, black = sculpted
```

Marble opts out of macOS Game Mode (`GCSupportsGameMode` / `LSSupportsGameMode` = false), since
a full-screen Metal window can otherwise look like a game to the system.

## Files

- `Photos/`: cleaned crops from `TimCookReference/` (bundled into the app)
- `Models/`: the downloaded Core ML depth model
- `Sources/Marble/`: the app
