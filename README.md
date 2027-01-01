# behind-text

Puts a big word behind the person in a video. It can also do two lines, or a number in front.

It runs on your Mac and uploads nothing.

I decided what it should do. Claude wrote the code, tests and this README.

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

## Does it work?

Positions and timing were checked against numbers worked out by hand, on drawn test clips. On real footage it has only been checked by eye, on one clip of one person, so watch your video before you post it.

[CHECKS.md](CHECKS.md) has the rest, including what was not checked.

## Licence

The code is MIT. The included font, Libre Caslon Condensed, is copyright 2023 The Libre Caslon Condensed Project Authors
and keeps its own licence, the SIL Open Font License 1.1, in [font/OFL.txt](font/OFL.txt).
