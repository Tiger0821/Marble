# Plan: SHARP face as the default bust (on our own Macs only)

_Draft 2026-12-10. Not started. Shane and Tiger agree on this before any code._

## Goal

On our two Macs, Marble's bust uses the more detailed face from Apple's SHARP model by default.
Nothing made with SHARP ends up in this repo or in a release, because the repo is public and
SHARP's license is research-only.

## Why not SHARP alone

SHARP turns one photo into 3D Gaussian splats (a `.ply` of soft blobs) in about a second, and it
runs on Apple Silicon (MPS). But it only rebuilds what the camera saw. Marble's head turns to
follow the mouse, so a SHARP-only bust would show holes at the sides and back.

So we **combine** them: the Hunyuan bust keeps the head's shape, sides and back, and only the
face area takes its depth from SHARP.

## What stays out of the repo

| Thing | Where it lives |
|---|---|
| SHARP code and weights | `~/Developer/sharp/` (each of us installs it) |
| SHARP `.ply` output and work files | `~/Developer/3d-tools/work/<photo>/` |
| SHARP-face busts | `~/Library/Application Support/Marble/Busts/<photo>.bust` |

In the repo: this plan, the blend script, the app change that looks in `Busts/`, and docs.
None of those contain SHARP code, weights or output.

The bundled `Photos/tim-wired.bust` stays the Hunyuan one, so anyone who downloads Marble
gets the same app as now.

## How it works

1. **Colour crop.** `Marble --dump-relief` also writes `color.png`: the photo cropped and scaled
   exactly like `lum.png`. Then SHARP's output lines up pixel for pixel with Marble's relief,
   with no crop maths afterwards.
2. **SHARP.** `sharp predict -i color.png -o <work>/sharp/` gives a `.ply`.
3. **Depth from the splats** (`tools/3d/sharp_depth.py`). Project each Gaussian's centre back into
   the image (SHARP uses OpenCV axes: x right, y down, z forward), keep the nearest one per pixel,
   fill small gaps and smooth lightly. The result is a depth map, `sharp_depth.png`.
4. **Blend onto the Hunyuan bust** (`tools/3d/sharp_face.py`), starting from the finished
   `Photos/<photo>.bust`:
   - Use only vertices the photo saw (the `seen` flag already in `.bust`).
   - The face area comes from the Vision face landmarks we already use in
     `refine_landmarks.py`: full weight inside the face, fading to zero at the hairline, ears
     and jaw, so the seam doesn't show.
   - SHARP's depth has a different scale. Fit `depth = a · sharp + b` to the Hunyuan depth over
     the face (robust, like the landmark fit), then move each face vertex toward the fitted
     SHARP depth by its weight.
   - If the mesh is too coarse in the face to hold the extra detail, subdivide the face area
     first.
   - Write `~/Library/Application Support/Marble/Busts/<photo>.bust`.
5. **App.** `BustModel.url(forPhoto:)` looks in `Application Support/Marble/Busts/` first, then
   next to the photo. That's what makes it the default on our Macs. The menu line that names
   the 3D model says which one is in use (for example "3D model: local, tim-wired.bust").
   Deleting a photo also trashes its local bust.

## Steps (one commit each, `swift test` before each)

1. `--dump-relief` writes `color.png`.
2. `BustModel` checks `Busts/` first; the deletion code and the menu line follow it.
   Test: copy the current `tim-wired.bust` into `Busts/`, edit it visibly, check Marble uses it.
3. `tools/3d/sharp_depth.py`: `.ply` → depth map, with a preview image to compare against
   Marble's own Depth Anything depth.
4. `tools/3d/sharp_face.py`: the blend, with before/after turntable renders.
5. Docs: a "SHARP face (local only)" section in `tools/3d/README.md`, and the new rule in
   STATUS.md.

Then compare on Tim Wired: at rest, turned left and right, and after a click bounce, Hunyuan
only vs Hunyuan + SHARP face. If it isn't clearly better, we stop and nothing changes for the
app.

## Guard rails

- `.gitignore` gets `*.ply`, `sharp_depth*.png` and `Busts/`, so a stray file can't be committed.
- `scripts/package.sh` already only packs the app bundle, and the local busts live outside it.
  We check once that a built DMG has no `Busts/`.
- Don't regenerate a backup wallpaper or README picture with the SHARP bust and commit it.
- New STATUS.md rule (replaces the current SHARP line):
  > SHARP (Apple, research-only license) may be used **locally**: its weights, `.ply` output and
  > the busts made from it live outside the repo (`Application Support/Marble/Busts/`). Never
  > commit or release anything made with SHARP, including screenshots and backdrops.

## Open questions

- Does SHARP's `.ply` record the focal length it assumed? If not, we use its default to project
  the centres back. Check on the first real run.
- How big is the face area: just the face landmarks, or out to the ears and hairline too?
  Decide after seeing the first blend.
- Should the user-added photos (already in Application Support, never in the repo) get a
  SHARP face automatically when they're added? Not in this plan: it would mean Marble running
  Python + PyTorch at runtime. Manual for now.

## Licence note

Apple's model license allows research use only. Using it for our own wallpaper is outside
that wording even if it stays private. We're choosing to accept that small risk for local use,
and we never redistribute it. (Not legal advice; just what the license text says.)
