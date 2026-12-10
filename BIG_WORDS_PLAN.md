# Big Words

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
