# What was checked

**Tested:** positions, sizes, times and all five entrances were worked out by hand and compared with real output frames. That covers
layering, two lines, the clean exit, length, sound, rotation, letters with tails, naming frames where nobody is found, warning
of a picture cut under the word or a word mostly hidden, and refusing bad input. The clips are drawn and the person shapes are made up.

**Checked by eye only:** one real clip of one person, with two lines and each entrance. In `slam`, large letters passing
behind dark hair left a faint light rim for a few frames. Also one made-up picture of two people side by side: the word goes
above the higher head, and Vision lost them in 6 of 90 frames, which the tool named.

**Not covered by these tests:** how well Vision, or the backup, cuts out a real person. The backup on rotated clips, and
the limit for a half see-through person, were only checked by hand. Flicker and raised hands were not checked. The
macOS and tools versions in the README come from reading the code, not from trying an older Mac.

**Lean:** [Fit.lean](Fit.lean) proves, for a model of the placement sums, that the resting text stays inside the safe
area. The model was written by reading the Swift and was not checked against the compiled tool, and it says nothing
about the picture work, which is most of this.

    python3 test_behind_text.py      # a few minutes; needs ffmpeg with libx264 and libx265

On a Mac that runs everything. Elsewhere the tests of the tool itself are skipped and only the script is tested. The
font check needs `pip install fonttools` and the Lean check needs Lean 4; each is skipped without it.
