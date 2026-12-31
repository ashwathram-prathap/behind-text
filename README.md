# behind-text

Puts one large word behind the person in a video, and optionally a number in front. Runs on your Mac and uploads nothing.

**This was built with AI.** A person set the goal and made the decisions. Claude wrote the code, tests and this page.

## Use it

Needs a Mac with Apple's command line tools (`xcode-select --install`).

    ./behind-text clip.mov WORD out.mp4
    ./behind-text clip.mov WORD out.mp4 --front 100
    ./behind-text clip.mov WORD out.mp4 --word-bottom 700 --front-top 1400

The word may not contain a digit, because a head could hide it. Put numbers in front. Words with g, j, p, q or y stop at
the top of the hair, because a hidden tail changes the word. The positions are pixels from the top of a 1080x1920 frame,
for when the automatic placement is wrong. The first run takes longer because it compiles the tool. Output is standard
dynamic range, not HDR. Set `BEHIND_TEXT_FONT` to use another font file.

Apple's Vision framework finds the person in each frame, so how clean the edges look depends on the footage. If it loses
the person, the tool hides the word behind everything in the foreground instead, and lists those frames for you to look
at. If nothing is found at all, it says DO NOT USE AS IS and names the frames. Watch the result before you post it.

## What was checked

**Tested:** pictures worked out by hand are compared with real output frames, covering layering, placement, length,
sound, words with tails, naming frames where nobody is found, and refusing bad input. The clips are drawn and the person shapes are made up.

**Not covered by these tests:** how well Vision, or the backup, cuts out a real person. The backup on
rotated clips, and the limit for a half see-through person, were only checked by hand. Flicker and raised hands were not
checked. There is no Lean proof, because this is mostly picture work.

    python3 test_behind_text.py      # about a minute; needs ffmpeg with libx264 and libx265

## Licence

The code is MIT. The included font, Inter Tight, is copyright 2022 The Inter Project Authors and keeps its own licence,
the SIL Open Font License 1.1, in [font/OFL.txt](font/OFL.txt).
