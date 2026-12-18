# Big centred lyrics: plan (waiting for your OK)

The other half of the Edge Light reference (`REFERENCE_NOTES.md › Visual feel`): a word or two at a
time, huge, in the middle of the screen. Our own design; nothing from VoxelVerse's code, fonts,
style names or branding.

## What it looks like

A new motion called **Shout**, in Settings › Lyrics under *Words*.

- **One chunk at a time.** A line is cut into chunks of one or two words (`Phrases.split`, most 2;
  a long word stands alone; Chinese and Japanese get 2–3 characters). The chunk being sung fills
  the middle, as big as fits (about 85% of the width, never more than half the height), heavy
  rounded sans, lowercase for Latin text, tight tracking.
- **Hierarchy.** The sung chunk is the largest, in the highlight colour. The chunk before it
  shrinks to about a third of the size and floats up, dimmed; the next chunk waits small below,
  dim, so you can read ahead. Anything older fades out.
- **Motion.** Each chunk snaps in on its first word (scale from 0.7 with a small overshoot, a
  slight tilt that alternates left and right per chunk), then pulses a little on the beat
  (`LyricsBeat`, same as the other motions). Pure function of time, so a seek or a pause stays
  correct.
- **Colour.** Monochrome like the wallpaper: white on Black, ink on White, through the same
  `LyricsAppearance` the other motions use (so the cover-colour accent still applies when on).
  Soft edges via `SoftEdges`.

## Where it sits (one decision for you)

Other motions keep the lyrics column clear of the picture (`PictureLayout`). "Centred on the
screen" means the words would land on the bust. Proposal: **centre in the column the layout
leaves, and centre on the whole screen when Settings › Lyrics › Full screen is on** (where the
picture is already behind the words). Alternative: always centre on the whole screen.

## Code

- `Sources/Marble/Lyrics/Motions/ShoutWords.swift`: the style (about 200 lines, like Lean).
- `Sources/LyricsCore`: a small pure `Chunks.plan(words, cjk:)` so the cutting is unit-tested
  (Foundation only), reusing `Phrases` rules.
- `LyricStyles.swift`: `.shout` case (title, blurb, `motion: .continuous(exit: 0.6)`, 60 fps,
  group Words, `render`).
- `STATUS.md` and `README`'s motions list; remove the idea from *Ideas, not started*.

## Checking it

1. `swift test`: chunking cases (one word, long word, punctuation, CJK, empty line, lone last word).
2. `Marble --snapshot … --lyrics-at 12 --style shout` at three song times, Black and White palettes,
   normal and `--full-screen`, to check size, centring, overflow of a long word, and the picture.
3. A short demo clip for the beat pulse. Not yet heard with a live song until you try it.

Not in this change: new fonts, per-word colour, or any change to the other motions.
