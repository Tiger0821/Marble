# Making a real 3D bust for a photo

Marble draws a photo as a 2.5D relief unless a fitted 3D model sits next to it as
`<photo>.bust` (for example `Photos/tim-wired.bust`). This folder makes that file with free tools:

1. **Shape**: [Hunyuan3D-2mini](https://huggingface.co/tencent/Hunyuan3D-2mini), Tencent's
   open image-to-3D model, runs locally on the Mac GPU (MPS). It is under Tencent's
   non-commercial community license, so it's for personal use.
2. **Cleanup**: Blender, headless. It keeps the main piece, fills holes, smooths, decimates and
   renders a turntable preview.
3. **Fit**: the mesh is posed and scaled so its front silhouette matches Marble's own crop of
   the photo. Each vertex gets photo coordinates, a depth, and whether the photo saw it.
4. **Face alignment**: the outline alone can't tell where the face sits inside it, and generated
   faces are often shorter or shifted (tim-wired's chin came out ~30 px too high, so the photo's
   chin was painted on the neck and smeared when the head turned). Apple Vision finds 76 face
   landmarks on the photo and on a shaded render of the mesh. A robust affine fit then moves the
   mesh's face onto the photo's, fading to zero toward the silhouette so the outline and the rest
   view stay put. It repeats until the landmarks agree (tim-wired: 12.6% → 2.2% of face height).

## Setup (once, ~6 GB including weights)

```bash
mkdir -p ~/Developer/3d-tools && cd ~/Developer/3d-tools
git clone --depth 1 https://github.com/Tencent/Hunyuan3D-2.git
uv venv --python 3.11 .venv && source .venv/bin/activate
uv pip install scipy torch torchvision "diffusers>=0.32,<0.33" "transformers>=4.46,<4.50" "huggingface_hub>=0.28,<0.30" einops omegaconf trimesh tqdm accelerate \
  opencv-python-headless numpy scikit-image pyyaml safetensors huggingface_hub pillow pymeshlab
cp /path/to/3DWallpaper/tools/3d/*.py /path/to/3DWallpaper/tools/3d/landmarks.swift .
swiftc -O landmarks.swift -o landmarks       # Apple Vision face landmarks, used by refine_landmarks.py
```

## Per photo

```bash
P=tim-wired; T=~/Developer/3d-tools; W=$T/work/$P
.build/release/Marble --dump-relief Photos/$P.png $W            # Marble's crop: mask, depth, lum
ffmpeg -i $W/lum.png -i $W/mask.png -filter_complex "[0]format=rgb24[c];[1]format=gray[a];[c][a]alphamerge" $W/cutout.png
python $T/gen_shape.py $W/cutout.png $W/raw.obj 30 320 1234     # ~minutes on an M2 Pro
/Applications/Blender.app/Contents/MacOS/Blender -b -P $T/blender_clean.py -- $W/raw.obj $W/clean.obj $W/turntable
python $T/align_mesh.py $W/clean.obj $W $W/fit.bust $W/fit         # silhouette fit
python $T/refine_landmarks.py $W/fit.bust $W Photos/$P.bust $W/lm   # face alignment; writes the model next to the photo
scripts/build-app.sh --run
```

Delete `Photos/<photo>.bust` to go back to the 2.5D relief for that photo.

Note: transformers 5.x renamed the DINOv2 attention weights, so Hunyuan3D-2's checkpoint fails to
load with "Missing key(s) … q_proj". That's why the setup pins transformers, plus the diffusers and huggingface_hub versions from the same period.

## SHARP face (local only)

Apple's [SHARP](https://github.com/apple/ml-sharp) turns one photo into 3D Gaussians and gets the
face closer to the photo than Hunyuan does. Its license is **research use only**, so this step runs
on your own Mac and its output never goes in the repo (see `SHARP_PLAN.md`).

```bash
mkdir -p ~/Developer/sharp/checkpoints && cd ~/Developer/sharp
git clone --depth 1 https://github.com/apple/ml-sharp.git
uv venv --python 3.13 .venv && source .venv/bin/activate
uv pip install -r ml-sharp/requirements.txt trimesh
curl -fL -o checkpoints/sharp_2572gikvuh.pt https://ml-site.cdn-apple.com/models/sharp/sharp_2572gikvuh.pt  # 2.8 GB

P=tim-wired; W=~/Developer/3d-tools/work/$P; R=/path/to/Marble
$R/.build/release/Marble --dump-relief $R/Photos/$P.png $W          # also writes color.png
mkdir -p $W/in && cp $W/color.png $W/in/$P.png
sharp predict -i $W/in -o $W/sharp -c ~/Developer/sharp/checkpoints/sharp_2572gikvuh.pt   # ~1 min on MPS
python $R/tools/3d/sharp_depth.py $W/sharp/$P.ply $W $W/depth
python $R/tools/3d/sharp_face.py $R/Photos/$P.bust $W $W/depth \
    ~/Library/Application\ Support/Marble/Busts/$P.bust $W/prev
```

Or all of that in one go, for any photo: `tools/3d/sharp_photo.sh <photo>`. A photo with a
`.bust` beside it gets a bust with a SHARP face; any other photo (drawn as a 2.5D relief) gets
`Busts/<photo>.depth`, SHARP's depth, used instead of Depth Anything.

Then Settings › Wallpaper › Face switches between With SHARP and Without SHARP. Builds ignore
local busts (`MARBLE_NO_LOCAL_BUSTS`), so nothing made from them ends up inside the app.

**Marble does this by itself.** Once SHARP is set up as above, `scripts/build-app.sh` copies the
helpers to `~/Library/Application Support/Marble/SharpTools` (macOS asks before an app reads
Desktop or Documents, where the repo often lives) and tells the installed Marble where they are.
Marble then runs `sharp_photo.sh` in the background for every photo without a SHARP version, one
at a time, the wallpaper's photo first; a photo you add goes to the front. Generate and time
pictures are skipped (they bring their own depth). It's logged in `Busts/sharp.log`, quitting
Marble stops the photo in progress, and a photo that fails isn't tried again until Marble
restarts. SHARP somewhere else than `~/Developer/sharp`:
`defaults write local.marble.livewallpaper sharpDir /path/to/sharp`. A released Marble never
runs it (no SharpTools, no checkpoint).
