# behind-text

Puts a big word, or a short phrase on two lines, behind the person in a video. A second part or a number can go in front.
Runs on your Mac and uploads nothing.

**This was built with AI.** A person set the goal and made the decisions. Claude wrote the code, tests and this page.

## Use it

Needs a Mac with macOS 14 or later and Apple's command line tools 15.3 or later (`xcode-select --install`). On anything
else the script says so and stops. `./behind-text --help` prints the instructions.

    ./behind-text clip.mov "FIRST / SECOND" out.mp4 --start 2.1 --second 2.5 --end 3.6
    ./behind-text clip.mov WORD out.mp4
    ./behind-text clip.mov WORD out.mp4 --front 100

The times are seconds from the start of the clip: when each part is said, and when the text should leave. Each line fades
in from left to right over 0.3 seconds unless you pick another entrance, and all of it leaves in one frame. It looks best if that frame is a cut, in the
pause after the line. Without times, the text is up for the whole clip. The tool prints when the text is up, so you can
hide your small captions for that time.

`--entrance NAME` picks how each line comes in:

| Energy | Name | What it does |
|---|---|---|
| Calm | `fade` | fades in from left to right, 0.3 s (the default) |
| Medium | `rise` | comes up from behind the shoulders, 0.45 s |
| Medium | `reveal` | comes up from behind its own bottom edge, 0.35 s |
| High | `land` | hits exactly on the word and settles, 0.15 s |
| High | `slam` | starts huge and hits on the word, and the whole picture jumps |

All but `fade` and `land` start to move slightly before the time you give: 0.1 s, or 0.2 s for `slam`.

Text is white with a soft shadow. Text behind is set in capitals, and a full stop at its end is dropped; text in front is
drawn as you type it. A `/` always starts the second line. Text behind may not contain a digit, because a head could hide
it: put numbers in front. The last line tucks slightly behind the top of the hair, except when something in it reaches
well below the line, because a hidden tail changes the word. In the included font, on a plain keyboard, those are
`Q` `J` `,` `;` `(` `)` `[` `]` `{` `}` `$` `@` `_` `|` `\`, and letters with a cedilla or an ogonek, such as Ç.

`--word-bottom` and `--front-top` set positions in pixels from the top of a 1080x1920 frame, from 270 to 1248, for when
the automatic placement is wrong. The first run takes longer because it compiles the tool. Output is standard dynamic
range, not HDR.
Set `BEHIND_TEXT_FONT` to use another font file. The rules for tails were worked out for the included font.

Apple's Vision framework finds the person in each frame, so how clean the edges look depends on the footage. If it loses
the person, the tool hides the text behind everything in the foreground instead, and lists those frames for you to look
at. If nothing is found at all, it says DO NOT USE AS IS and names the frames. Watch the result before you post it.

## What was checked

**Tested:** positions, sizes, times and all five entrances were worked out by hand and compared with real output frames. That covers
layering, two lines, the clean exit, length, sound, rotation, letters with tails, naming frames where nobody is found, warning
of a picture cut under the word or a word mostly hidden, and refusing bad input. The clips are drawn and the person shapes are made up.

**Checked by eye only:** one real clip of one person, with two lines and each entrance. In `slam`, large letters passing
behind dark hair left a faint light rim for a few frames. Also one made-up picture of two people side by side: the word goes
above the higher head, and Vision lost them in 6 of 90 frames, which the tool named.

**Not covered by these tests:** how well Vision, or the backup, cuts out a real person. The backup on rotated clips, and
the limit for a half see-through person, were only checked by hand. Flicker and raised hands were not checked. The
macOS and tools versions above come from reading the code, not from trying an older Mac.

**Lean:** [Fit.lean](Fit.lean) proves, for a model of the placement sums, that the resting text stays inside the safe
area. The model was written by reading the Swift and was not checked against the compiled tool, and it says nothing
about the picture work, which is most of this.

    python3 test_behind_text.py      # a few minutes; needs ffmpeg with libx264 and libx265

On a Mac that runs everything. Elsewhere the tests of the tool itself are skipped and only the script is tested. The
font check needs `pip install fonttools` and the Lean check needs Lean 4; each is skipped without it.

## Licence

The code is MIT. The included font, Libre Caslon Condensed, is copyright 2023 The Libre Caslon Condensed Project Authors
and keeps its own licence, the SIL Open Font License 1.1, in [font/OFL.txt](font/OFL.txt).
