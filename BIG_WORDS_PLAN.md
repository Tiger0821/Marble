# Big Words

> **Removed on 2026-12-16.** The user asked to drop Floating and Big Words and to take lyric
> motions from folia-major instead; Glow (Settings › Lyrics › Motion) replaced them. This plan is
> kept as a record. The code is in git history before that date.

A third place for lyrics, next to On Wallpaper and Floating: the current line, huge and centred
on the main screen, building word by word as it's sung. While a song with lyrics plays, the bust
fades away, so only the words and the edge light are left.

The user asked for it from a clip by the paid wallpaper app we use only as a reference for the
general feel (see `REFERENCE_NOTES.md`). This is our own design: no code, assets, fonts, motion
curves, style names or branding from it.

## What it looks like

- One line at a time, centred, in the Mac's own system font at its heaviest weight. Long lines
  wrap onto up to 3 rows, balanced so the rows are about as long as each other, and the type
  shrinks until it fits.
- The whole line is laid out first, so words never shift: each one appears in its place as it's
  sung, rising a little, growing to full size and coming into focus in about 0.3 s.
- The word being sung is in the accent colour; words already sung stay in the wallpaper's ink,
  a little paler. The accent is the most vivid colour of the song's cover, kept bright enough to
  read on the background (or the ink when there's no cover).
- When the next line starts, the old one drifts up and fades out in 0.4 s.
- If a long gap follows a line, it stays 3 s after the last word, then fades, and three soft dots
  breathe in the middle until the singing starts again. Instrumental breaks and the intro show
  the dots too.
- With Bounce on, the word being sung swells a little on each beat.
- The edge light, when it's on, stays behind the words.

## The bust

- While a song with lyrics is playing (or its lyrics are loading), a cover in the background
  colour fades in over the bust in 0.8 s, and the 3D drawing on the main screen pauses.
- When the music pauses or stops, or the song has no lyrics, the bust fades back in after 1.5 s
  (so a song change doesn't flash it).

## Timing

- Lyrics with word timings (enhanced LRC) land each word on time.
- Otherwise the words are spread over the line by their length, as the other styles already do.

## Stages

1. `LyricsCore/BigWords.swift`: the scene at any time (which words show, how far each has come in,
   which is being sung, the old line leaving, the dots), the balanced fitting of a line into rows,
   and the accent colour. Tests.
2. Marble: the Big Words view, the cover over the bust (pausing the main screen's Metal view),
   the Where tile and its preview in Settings, beats and cover colours in this mode, and
   `--big-words` for `--snapshot`.
3. Pictures and a clip of the demo song, then `STATUS.md`.

## After 1.5: pauses, the title, and Wild

- After 5 s of pause the lyrics fade away in every mode; in Big Words the bust comes back with them
  (before, it came back after 1.5 s under words that stayed). They return when the music plays.
- Before the first sung line, Big Words shows the song's title, with the artist in the accent
  colour, instead of the dots.
- **Wild**, a second Big Words motion next to **Calm** (Settings › Lyrics, under Where), which stays
  as it is. The user asked for big, exaggerated motion like their reference clip; this is our own:
  - One word at a time, as big as the screen allows. Words sung less than 0.25 s apart land
    together (at most 3), so fast lines don't strobe (CJK lines land 2–3 characters at a time).
  - Each word slams in from close to the camera in 0.12 s, accelerating, blurred, with zoom trails
    and from a slight angle; it squashes on impact and springs back over about half a second.
  - Every word has its own small tilt and way in. The next word knocks the old one away: it flies
    off, growing and blurring, in the direction the new one pushes it.
  - Colours take turns through the cover's colours, each made readable on the background.
  - The word kicks and shakes on the beat (Bounce sets how hard).
  - Reduce Motion uses Calm. The intro title, the dots, the long-gap fade and the pause fade are
    shared.

## After 1.6: Flight, and Wild bigger

The user asked for a new motion from the opening of their reference clip, "more mature", and for
Wild to be even more exaggerated. Studied frame by frame (not copied): in the opening the screen
shows the word being sung big, with the next few words waiting small in the distance, rising and
zig-zagging towards a point above the centre. On each word the old one grows, drops and streaks
past in about 0.13 s while the next glides forward into place in about 0.27 s.

- **Flight**, a third Motion (Calm / Wild / Flight), our own take on a fly-through:
  - The song is laid out as stops along a path: the title, each group of words (grouped as Wild
    groups them), and an empty stop for each break or long gap. Lines are further apart than words.
  - A real perspective camera flies from stop to stop with a brisk start and a long settle, setting
    off a little before each word so it's nearly there as it's sung (`FlightWords`, tested).
  - Further stops are smaller, higher (the path climbs to a horizon above the centre), softly out
    of focus and fainter; they alternate left and right. The word in focus is in the cover's colour
    with its glow, turning from the ink as it arrives. A passed word grows, drops and blurs away.
  - The beat nudges the camera forward; the camera drifts slowly, nearer things shifting more.
  - In a gap the screen empties (no dots, as elsewhere in Big Words since main dropped them): the
    words ahead fade away and come back just before the singing does.
  - Reduce Motion uses Calm.
- **Wild, bigger**: words fill the screen edge to edge (up to 94% of the width), slam in from 4x in
  0.1 s with four trails, squash harder, and the landing shakes the screen and flashes the word's
  colour for 0.3 s. Stronger beat kick; faster, further, spinning knock-away.

## After 1.7: Wild with two colours and moving letters

The user asked for Wild to use only a few colours per song, to animate the words themselves ("like
changing the font to swigilly thingy"), and to zoom out a little so a word is seen whole. Studied
the reference reels (not copied): each song or scene keeps to two colours, and the letters move as
a word arrives (bent into an arc, rippling, stretched tall), with the typeface changing between
scenes.

- **Two colours per song** (`CoverColors.pair`, tested): the cover's most vivid colour and the
  colour most unlike it in hue (at least 30° away), both made readable. Words take turns between
  them through the song; a cover with one colour pairs it with the ink.
- **Moving letters** (`WildWords.Move` and `WildWords.letter`, tested): Wild draws each letter on its
  own, and each group lands with one of three moves, picked by its seed:
  - wave: a wave runs across the letters and settles flat;
  - arc: the word arrives bent, springs the other way on impact and straightens;
  - stretch: a ripple of tall letters runs first to last after the impact, and the letters
    stretch on the beat.
  Every move is still once the word has settled (but for the stretch move's beat).
- **Three typefaces**, taking turns line by line: macOS's own heavy sans, serif and rounded.
- **Zoomed out a little**: words fit 78% of the width instead of 94%, a landed word is always kept
  whole on screen whatever the squash, overshoot or kick, and the view eases back 6% over 0.6 s
  after each landing (`WildWords.zoom`, tested).
- **Word-by-word timing** (NetEase's, for Chinese, Japanese and Korean songs): checked on invented
  Chinese lines with `--lrc <file>`. Characters sung close together land together (up to three),
  a word that is only a space never starts a group, and a group lands when its first real word is
  sung (tested for Wild and Flight). Chinese serif lines use macOS's Song-style serif.

## After 1.8: Wild smoother and gentler

Seen live, the user found Wild laggy and too harsh on the eyes ("not too 炸眼睛"). Two causes:

- **Heavy to draw.** Every frame blurred the whole screen (the word flying in, and the knocked word
  growing and blurring across the screen), drew a shadow glow around a screen-sized group, faded
  four screen-sized trail layers and a screen-sized flash, and shook the lot. On a Retina screen
  that's a dozen or so full-screen passes a frame, on top of the edge light.
- **Faster than the frame rate.** The shake repeated every 0.06 s (under four frames at 60 fps),
  the slam took six frames from 4x, and the squash wobbled every 0.2 s: stutter, not motion.

So Wild now:

- draws no blurs, shadows or see-through screen-sized layers: fading is in each letter's colour,
  and text widths are measured once and kept;
- has no flash and no screen shake;
- glides in from 1.6x over 0.2 s (an ease-out), setting off 0.2 s early so it still lands as it's
  sung (`WildWords.scene` works a `slamIn` ahead; the title can still be fading as the first word
  comes);
- lands with a soft squash that grows from nothing and springs back once, with no jump on landing
  (tested frame to frame);
- nods gently on the beat (5% instead of 22%, 1.5° instead of 5°), tilts less, has two faint
  trails instead of four;
- lets the last word drift off a little, shrink and fade over 0.25 s (fading from the first
  moment) instead of exploding towards the camera, and draws the fading title under the first word;
- waves, bends and stretches its letters less and more slowly, and is a little smaller (74% of the
  width).

`--bench <n>` on a Big Words snapshot prints how long a frame takes to draw (on the CPU, through
`ImageRenderer`, so it doesn't see the screen-sized passes the live window pays for).
