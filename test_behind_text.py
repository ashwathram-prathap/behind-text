"""Checks behind-text against answers worked out here, not taken from the tool.

Made-up masks and drawn clips only. How well Vision cuts out a real person is not tested here.
"""
import hashlib, json, os, re, struct, subprocess, tempfile, unittest, zlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

TOOL = Path(__file__).resolve().parent / "behind-text"
W, H = 1080, 1920
LEFT, RIGHT, TOP, BOTTOM = 65, 1015, 270, 1248       # the safe area, on a 1080x1920 frame
TEXT = (255, 255, 255)                               # white
BLOCKS = [(200, 40, 40), (40, 160, 60), (50, 70, 200), (20, 20, 20), (120, 120, 120), (190, 170, 60)]
WORDS = """faster ai go i o ll www mmm jpg gyp quay fjord typography bigger smaller lookup proof wrong free
why stop ship built code money time zero twice café naïve über don't re-do wait? no! a&b jjj fff
engineering jumping half it's""".split()
FRONTS = "3.1x 1 7 0.5 100% $4,000 1,000,000 -12 2x ½".split()


def ff(*args):
    return subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-n", *map(str, args)], check=True, capture_output=True).stdout


def probe(path, entries, *more):
    return json.loads(subprocess.run(["ffprobe", "-v", "error", *more, "-show_entries", entries, "-of", "json", str(path)],
                                     check=True, capture_output=True).stdout)


def png(path, w, h, row, channels=1):
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2 if channels == 3 else 0, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(b"".join(b"\0" + row(y) for y in range(h)), 1)) + chunk(b"IEND", b""))
    return path


def ink(plane, w, h, threshold=8):
    """Box around every pixel brighter than the threshold: left, top, right, bottom (right and bottom exclusive)."""
    plane = plane.translate(bytes(0 if v <= threshold else 1 for v in range(256)))
    rows = [y for y in range(h) if 1 in plane[y * w:(y + 1) * w]]
    if not rows:
        return None
    lines = [plane[y * w:(y + 1) * w] for y in rows]
    return min(l.index(1) for l in lines), rows[0], max(l.rindex(1) for l in lines) + 1, rows[-1] + 1


class BehindText(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.tmp.cleanup)
        d = cls.d = Path(cls.tmp.name)
        cls.n = 0
        sd = "-colorspace bt709 -color_primaries bt709 -color_trc bt709 -pix_fmt yuv420p".split()
        x264 = "-c:v libx264 -preset ultrafast -crf 8".split()
        # Six flat blocks, 2 across and 3 down, all different, so any flip or turn is visible.
        def row(y):
            a, b = BLOCKS[y // 640 * 2], BLOCKS[y // 640 * 2 + 1]
            return bytes(a) * 540 + bytes(b) * 540
        png(d / "blocks.png", W, H, row, 3)
        to709 = "scale=out_color_matrix=bt709:out_range=tv,setparams=color_primaries=bt709:color_trc=bt709"
        ff("-loop", 1, "-framerate", 30, "-i", d / "blocks.png", "-f", "lavfi", "-i", "sine=440:sample_rate=44100", "-t", 0.5,
           "-vf", to709, *x264, *sd, "-c:a", "aac", d / "blocks.mp4")
        ff("-loop", 1, "-framerate", 30, "-i", d / "blocks.png", "-t", 1.2, "-vf", to709, *x264, *sd, d / "blocks-long.mp4")
        for name, size in ("black", "1080x1920"), ("wide", "1920x1080"), ("small", "720x1280"), ("long", "1080x1920"):
            ff("-f", "lavfi", "-i", f"color=black:s={size}:r=30", "-t", 1.2 if name == "long" else 0.4, *x264, *sd, d / f"{name}.mp4")
        # Phone style: stored sideways or upside down, with a rotation tag. ffmpeg's transpose is the independent turn.
        for turn, vf in (90, "transpose=2"), (270, "transpose=1"), (180, "hflip,vflip"):
            ff("-loop", 1, "-framerate", 30, "-i", d / "blocks.png", "-t", 0.4, "-vf", f"{vf},{to709}", *x264, *sd, d / "t.mp4")
            ff("-display_rotation", -turn, "-i", d / "t.mp4", "-c", "copy", d / f"turn{turn}.mp4")
            (d / "t.mp4").unlink()
        for v in 0, 128, 255:
            png(d / f"m{v}.png", 108, 192, lambda y: bytes([v]) * 108)
        cls.run_tool("black.mp4", "warm", mask="m0.png", bottom=700)     # compile once, before parallel runs

    @classmethod
    def run_tool(cls, clip, word, *extra, mask=None, bottom=None, ok=True, dump=False, frame=10):
        cls.n += 1
        out = cls.d / f"out{cls.n}-{os.urandom(3).hex()}.mp4"
        args = [str(TOOL), str(cls.d / clip), word, str(out), *extra]
        if mask: args += ["--test-mask", str(cls.d / mask)]
        if bottom: args += ["--word-bottom", str(bottom)]
        if dump: args += ["--test-dump", str(out), "--test-frame", str(frame)]      # 10/30 s is after the 0.3 s fade
        r = subprocess.run(args, capture_output=True, text=True, timeout=60)
        if ok and r.returncode: raise AssertionError(r.stderr)
        if not ok:
            assert r.returncode != 0 and not out.exists(), r.stdout
            return r.stderr
        if dump:
            files = [Path(f"{out}.{n}.rgba") for n in ("source", "out")]
            data = [f.read_bytes() for f in files]
            for f in files: f.unlink()
            out.unlink()
            return data
        return out

    def pixels(self, clip, w=W, h=H, at=10):
        """One finished frame, turned upright by ffmpeg."""
        raw = ff("-i", clip, "-vf", f"select=eq(n\\,{at}),scale=in_color_matrix=bt709:in_range=tv,format=rgb24", "-frames:v", 1, "-f", "rawvideo", "-")
        self.assertEqual(len(raw), w * h * 3)
        return raw

    def test_blend(self):
        full = self.run_tool("blocks.mp4", "faster", mask="m255.png", bottom=900, dump=True)
        none = self.run_tool("blocks.mp4", "faster", mask="m0.png", bottom=900, dump=True)
        half = self.run_tool("blocks.mp4", "faster", mask="m128.png", bottom=900, dump=True)
        src = full[0]
        self.assertEqual(src, none[0]); self.assertEqual(src, half[0])
        for i, colour in enumerate(BLOCKS):                  # the source really is the drawn colours
            p = ((320 + 640 * (i // 2)) * W + 270 + 540 * (i % 2)) * 4
            for got, want in zip(src[p:p + 3], colour): self.assertAlmostEqual(got, want, delta=3)
        self.assertEqual(full[1], src, "mask 1 must return the original pixel")
        text = bytes((*TEXT, 255)); inside = outside = 0
        for p in range(0, len(src), 4 * 7):
            s, n, h = src[p:p + 4], none[1][p:p + 4], half[1][p:p + 4]
            if n == s:
                self.assertEqual(h, s); outside += 1
            else:
                inside += n == text
                for a, b, got in zip(s, n, h):               # 128/255 of the source, 127/255 of the text or its shadow
                    self.assertAlmostEqual(got, (128 * a + 127 * b) / 255, delta=1)
                if max(n[i] - s[i] for i in range(3)) <= 0:  # the shadow darkens by half at most
                    for a, b in zip(s, n): self.assertGreaterEqual(b, a * 0.5 - 1)
        self.assertGreater(inside, 5000); self.assertGreater(outside, 200000)

    def test_mask_position_front_and_fade(self):
        # Person only in the upper left: x < 540 and y < 800. The word is hidden there and nowhere else.
        png(self.d / "corner.png", W, H, lambda y: (b"\xff" * 540 + b"\0" * 540) if y < 800 else b"\0" * W)
        open_ = self.run_tool("black.mp4", "hhhh", mask="m0.png", bottom=900, dump=True)[1][0::4]
        cut = self.run_tool("black.mp4", "hhhh", mask="corner.png", bottom=900, dump=True)[1][0::4]
        for y in range(H):
            a, b = open_[y * W:(y + 1) * W], cut[y * W:(y + 1) * W]
            if y < 799: self.assertEqual(b[:539], bytes(539)); self.assertEqual(b[541:], a[541:])
            if y > 800: self.assertEqual(a, b)
        self.assertGreater(ink(open_, W, 800)[2], 541)
        self.assertLess(ink(open_, W, 800)[0], 539)
        # The number stays in front even where the mask is 1 everywhere, in pure white.
        front = self.run_tool("black.mp4", "word", "--front", "3.1x", "--second", "0", "--front-top", "1000", mask="m255.png", bottom=700, dump=True)[1]
        box = ink(front[0::4], W, H)
        self.assertEqual(box[1], 1000); self.assertAlmostEqual(box[3] - box[1], 150, delta=1)
        self.assertEqual(max(front[1::4]), 255)

    def test_fade_sweeps_from_left_to_right(self):
        # 0.3 s for the whole line, with a soft edge 0.35 of the line wide. A third of the way in (frame 3 of 30 fps) the
        # edge has reached 1.35 / 3 = 0.45 of the line: letters are solid up to 0.10, half there at 0.275, absent after 0.45.
        shots = {f: self.run_tool("black.mp4", "hhhh", mask="m0.png", bottom=900, dump=True, frame=f)[1][0::4] for f in (0, 3, 6, 9)}
        l, t, r, b = ink(shots[9], W, H)
        self.assertEqual(max(shots[0]), 0)
        seen = 0
        for f in 3, 6, 9:
            for y in range(t + 5, b - 5, 20):
                for x in range(l + 2, r - 2):
                    if shots[9][y * W + x] == 255:
                        share = (x + 0.5 - l) / (r - l)
                        want = max(0, min(1, (f / 9 * 1.35 - share) / 0.35))
                        self.assertAlmostEqual(shots[f][y * W + x], 255 * want, delta=3); seen += 1
        self.assertGreater(seen, 3000)
        # The same in the saved video, where the encoder adds a little error.
        px = self.pixels(self.run_tool("black.mp4", "hhhh", mask="m0.png", bottom=900), at=3)[0::3]
        # Only pixels 6 or more inside a letter in every direction: the encoder blurs the edges.
        deep = 0
        for y in range(t + 7, b - 7, 20):
            for x in range(l + 8, r - 8):
                if all(shots[9][(y + k) * W + x - 6:(y + k) * W + x + 7] == b"\xff" * 13 for k in range(-6, 7)):
                    deep += 1
                    self.assertAlmostEqual(px[y * W + x], 255 * max(0, min(1, (0.45 - (x + 0.5 - l) / (r - l)) / 0.35)), delta=12)
        self.assertGreater(deep, 1000)

    def test_entrances(self):
        # Two flat-ended letters, capitals 270 tall, resting from 630 to 900. Said at 0.2 s (frame 6 of 30), gone at 1 s.
        # The shutter is open for half a frame, 1/60 s, so a moving line is the average of its places over that time.
        args = ("--start", "0.2", "--end", "1")
        def at(name, f, word="hh", mask="m0.png", clip="long.mp4", more=args):
            return self.run_tool(clip, word, *more, "--entrance", name, mask=mask, bottom=900, dump=True, frame=f)
        plane = lambda *a, **k: at(*a, **k)[1][0::4]
        def weigh(p, y0=0, y1=H):      # total brightness, and its middle across and down
            rows = [(y, p[y * W:(y + 1) * W]) for y in range(y0, y1)]
            total = sum(sum(r) for _, r in rows)
            return total, sum(i * v for _, r in rows for i, v in enumerate(r) if v) / total + 0.5, sum(y * sum(r) for y, r in rows) / total + 0.5
        # The average of (1 - u) to a power while u goes from a to b, from the integral.
        mean = lambda a, b, n: ((1 - a) ** (n + 1) - (1 - b) ** (n + 1)) / ((n + 1) * (b - a))
        rest = at("fade", 20); l, t, r, b = ink(rest[1][0::4], W, H); mass, mx, my = weigh(rest[1][0::4])
        # Every entrance: nothing early, and once in, the very same picture as the fade. (starts, first frame at rest)
        for name, start, done in ("fade", 6, 15), ("rise", 3, 17), ("reveal", 3, 14), ("land", 6, 11), ("slam", 0, 12):
            with self.subTest(entrance=name):
                if start: self.assertIsNone(ink(plane(name, start - 1), W, H))
                self.assertIsNotNone(ink(plane(name, start + 2), W, H))
                self.assertEqual(at(name, done)[1], rest[1])
                self.assertNotEqual(at(name, done - 2)[1], rest[1])
                # Where the person covers everything the picture is untouched while the line moves, so no edge can flicker.
                if name != "slam":
                    for f in (start + 1, (start + done) // 2):
                        src, out = at(name, f, mask="m255.png", clip="blocks-long.mp4")
                        self.assertEqual(src, out)
        half = lambda since, seconds: (since / seconds, (since + 1 / 60) / seconds)
        # A second line is absent until it starts to move, though the first is already up. Said at 0.1 and 0.6 (frame 18).
        late = ("--start", "0.1", "--second", "0.6", "--end", "1.15")
        for name, start in ("rise", 15), ("reveal", 15), ("land", 18), ("slam", 12):
            with self.subTest(second=name):
                self.assertIsNone(ink(plane(name, start - 1, "hh / hh", more=late)[690 * W:], W, H - 690))
                low = lambda f: sum(plane(name, f, "hh / hh", more=late)[800 * W:])
                self.assertEqual(low(start - 1), 0); self.assertGreater(low(start + 3), 0)
        # Rise: from 330 lower, (1-u)^3 over 0.45 s. Solid after 0.35 of the way, so at frame 9 nothing is lost.
        got = weigh(plane("rise", 9))
        self.assertAlmostEqual(got[2], my + 330 * mean(*half(0.2, 0.45), 3), delta=1); self.assertAlmostEqual(got[1], mx, delta=0.5); self.assertAlmostEqual(got[0] / mass, 1, delta=0.02)
        # Reveal: 270 + 24 lower times (1-u)^3 over 0.35 s. By the end of frame 6's shutter u = 1/3, so the tops have
        # reached 630 + 294 x 8/27 = 717.1, and nothing shows more than 16 below the resting bottom.
        box = ink(plane("reveal", 6), W, H)
        self.assertAlmostEqual(box[1], 717.1, delta=3); self.assertLessEqual(box[3], 917); self.assertGreater(box[3], 900)
        # Land: 1.22 as large on the word itself, about its own middle (765).
        box = ink(plane("land", 6), W, H)
        for got, want in zip(box, (mx - (mx - l) * 1.22, 765 - 135 * 1.22, mx + (r - mx) * 1.22, 765 + 135 * 1.22)): self.assertAlmostEqual(got, want, delta=2.5)
        # Slam: 1 + 1.5 x 0.75 = 2.125 as large halfway (frame 3), then exactly its own size on the word (frame 6), when the
        # whole picture is 1.035 as large about its middle (540, 960) for a moment.
        box = ink(plane("slam", 3), W, H)
        self.assertAlmostEqual(box[1], 765 - 135 * 2.125, delta=2.5); self.assertAlmostEqual(box[3], 765 + 135 * 2.125, delta=2.5)
        box = ink(plane("slam", 6), W, H)
        for got, want in zip(box, (540 + (l - 540) * 1.035, 960 - 330 * 1.035, 540 + (r - 540) * 1.035, 960 - 60 * 1.035)): self.assertAlmostEqual(got, want, delta=1.5)
        src, out = at("slam", 6, mask="m255.png", clip="blocks.mp4", more=("--start", "0.2"))
        self.assertNotEqual(src, out)
        for i, colour in enumerate(BLOCKS):      # blocks stay where they were to within the jump, with no empty border
            for x, y in ((270, 320), (2, 2)) if i == 0 else ((270 + 540 * (i % 2), 320 + 640 * (i // 2)),):
                p = (y * W + x) * 4
                for g, w in zip(out[p:p + 3], colour): self.assertAlmostEqual(g, w, delta=3)
        for gone in "bounce", "focus", "slide":      # focus and slide were tried and dropped
            self.assertIn("must be one of fade, rise, reveal, land, slam", self.run_tool("black.mp4", "hh", "--entrance", gone, mask="m0.png", bottom=900, ok=False))
        self.assertIn("come in", self.run_tool("black.mp4", "hh", "--start", "0.05", "--end", "0.3", "--entrance", "rise", mask="m0.png", bottom=900, ok=False))

    def test_two_lines_and_their_times(self):
        # H is flat at both ends. Capitals are 195 tall for two lines and the lines are 1.13 x 195 = 220.35 apart, so
        # with the bottom at 900 the second line covers 705 to 900 and the first 484.65 to 679.65.
        args = ("--start", "0.2", "--second", "0.5", "--end", "1")
        at = lambda f: self.run_tool("long.mp4", "hh / hh", *args, mask="m0.png", bottom=900, dump=True, frame=f)[1][0::4]
        box = lambda plane, y0, y1: ink(plane[y0 * W:y1 * W], W, y1 - y0)
        for f, first, second in (5, 0, 0), (6, 0, 0), (15, 1, 0), (24, 1, 1), (29, 1, 1), (30, 0, 0), (33, 0, 0):   # 30 fps: in at 6 and 15, a clean cut at 30
            with self.subTest(frame=f):
                plane = at(f)
                for shown, y0, y1, top, bottom in (first, 0, 690, 484.65, 679.65), (second, 690, H, 705, 900):
                    got = box(plane, y0, y1)
                    self.assertEqual(got is not None, bool(shown))
                    if got:
                        self.assertAlmostEqual(got[1] + y0, top, delta=1); self.assertAlmostEqual(got[3] + y0, bottom, delta=1)
                        self.assertAlmostEqual((got[0] + got[2]) / 2, 540, delta=1)
        # One line: capitals 270 tall.
        l, t, r, b = ink(self.run_tool("black.mp4", "hh", mask="m0.png", bottom=900, dump=True)[1][0::4], W, H)
        self.assertAlmostEqual(t, 630, delta=1); self.assertAlmostEqual(b, 900, delta=1)
        # A front part waits for --second too, and the frame is untouched while nothing is up.
        for f, front in (14, 0), (24, 1), (30, 0):
            plane = self.run_tool("long.mp4", "hh", *args, "--front", "hh", "--front-top", "1000", mask="m0.png", bottom=700, dump=True, frame=f)[1][0::4]
            self.assertEqual(box(plane, 950, H) is not None, bool(front))
        src, out = self.run_tool("blocks.mp4", "hh", "--end", "0.4", mask="m128.png", bottom=900, dump=True, frame=12)
        self.assertEqual(src, out)

    def test_specks_in_the_mask_do_not_cut_the_letters(self):
        # A person 300 wide from y = 900 down (306,000 pixels), and a hairline on the wall 2 wide and 600 tall (1,200, under 1%).
        def rows(line):
            wall = bytearray(W); person = b"\0" * 390 + b"\xff" * 300 + b"\0" * 390
            if line: wall[300:302] = b"\xff\xff"
            return lambda y: person if y >= 900 else bytes(wall) if 250 <= y < 850 else b"\0" * W
        png(self.d / "clean.png", W, H, rows(False)); png(self.d / "hairline.png", W, H, rows(True))
        a, b = (self.run_tool("black.mp4", "hhhh", mask=m, dump=True)[1] for m in ("clean.png", "hairline.png"))
        self.assertIsNotNone(ink(a[0::4], W, H)); self.assertEqual(a, b)

    def test_bounds(self):
        # Head top at y = 700: the bottom edge belongs at 790, or 0.45 of the word's height lower for small words.
        png(self.d / "head.png", W, H, lambda y: (b"\0" * 400 + b"\xff" * 280 + b"\0" * 400) if y >= 700 else b"\0" * W)
        def one(job):
            clip, word, extra, bottom, mask = job
            return ink(self.run_tool(clip, word, *extra, mask=mask, bottom=bottom, dump=True)[1][0::4], W, H)
        jobs = [("black.mp4", w, (), b, "m0.png") for w in WORDS for b in (700, 1248)]
        pairs = [("black.mp4", f"{a} / {b}", ("--second", "0"), 1000, "m0.png") for a, b in zip(WORDS, WORDS[7:] + WORDS[:7])]
        jobs += pairs
        fronts = [("black.mp4", "word", ("--front", f, "--second", "0", "--front-top", t), 700, "m255.png") for f in FRONTS for t in ("800", "1150")]
        with ThreadPoolExecutor(4) as pool:
            boxes, fboxes = list(pool.map(one, jobs)), list(pool.map(one, fronts))
        for job, box in zip(jobs + fronts, boxes + fboxes):
            with self.subTest(job=job):
                self.assertIsNotNone(box)
                l, t, r, b = box
                self.assertTrue(LEFT <= l and r <= RIGHT and TOP <= t and b <= BOTTOM, box)
                self.assertAlmostEqual((l + r) / 2, 540, delta=1)
        for job, (l, t, r, b) in zip(jobs, boxes):
            with self.subTest(job=job):
                self.assertAlmostEqual(b, job[3], delta=1)
                self.assertTrue(r - l >= 897 or b - t >= (413 if job in pairs else 267), "900 wide, or 270 tall (two lines: 195 + 220.35)")
        # Whole word uncovered (black source), so the bottom edge is measurable beside the head.
        got = self.run_tool("black.mp4", "hhhh", mask="head.png", dump=True)[1][0::4]
        l, t, r, b = ink(got, W, H)
        self.assertAlmostEqual(b, 700 + min(90, (b - t) * 0.45), delta=1)
        self.assertEqual(ink(b"".join(got[y * W + 405:y * W + 675] for y in range(702, H)), 270, H - 702), None)

    def test_tails(self):
        # Head top at y = 700, across the whole width, so anything tucked is hidden. Words with tails must stay whole
        # and end at the hair; the rest still tuck. In this font's capitals, Q and J reach below the line, and so do commas.
        png(self.d / "wide-head.png", W, H, lambda y: b"\xff" * W if y >= 700 else b"\0" * W)
        for w in "joy", "quay", "jpg", "yes, no", "gyp", "typography", "faster", "hhhh", "ship", "or":
            tail = bool(set(w) & set("jq,"))
            with self.subTest(word=w):
                got = self.run_tool("black.mp4", w, mask="wide-head.png", dump=True)[1][0::4]
                l, t, r, b = ink(got, W, H)
                self.assertTrue(LEFT <= l and r <= RIGHT and TOP <= t)
                self.assertAlmostEqual(b, 700, delta=1)
                whole = self.run_tool("black.mp4", w, mask="m0.png", bottom=700, dump=True)[1][0::4]
                L, T, R, B = ink(whole, W, H)
                if tail:                       # nothing hidden: same picture as with no person at all
                    self.assertAlmostEqual(b - t, B - T, delta=1)
                    self.assertGreater(sum(abs(x - y) <= 8 for x, y in zip(got[::7], whole[::7])), 0.999 * len(got[::7]))
                else:                          # same word, moved down by the tuck, so that much less of it shows
                    self.assertGreater(t, T + 20)

    def test_nobody_is_said_plainly(self):
        # Real Vision. A frame with a drawn head and shoulders, then black: no finder can see anyone in black.
        figure = lambda y: bytes(v for x in range(W) for v in (
            (225, 180, 150) if (x - 540) ** 2 / 200 ** 2 + (y - 850) ** 2 / 260 ** 2 < 1 else
            (30, 40, 90) if y > 1080 and abs(x - 540) < 200 + (y - 1080) else (150, 170, 175)))
        png(self.d / "fig.png", W, H, figure, 3)
        ff("-loop", 1, "-framerate", 30, "-t", 0.4, "-i", self.d / "fig.png", "-f", "lavfi", "-t", 0.2, "-i", f"color=black:s={W}x{H}:r=30",
           "-filter_complex", "[0]format=yuv420p,setsar=1[a];[1]format=yuv420p,setsar=1[b];[a][b]concat=n=2", "-c:v", "libx264", "-preset", "ultrafast", self.d / "leaves.mp4")
        r = subprocess.run([TOOL, self.d / "leaves.mp4", "word", self.d / "leaves-out.mp4", "--word-bottom", "600"], capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertRegex(r.stdout, r"DO NOT USE AS IS: nobody found in 6 of 18 frames.*: 12-17\.")

    def test_warns_of_a_cut_or_a_hidden_word(self):
        # Black for 15 frames, then white: one cut, at 15/30 = 0.50 s. The fade gains 255/30 = 8.5 a frame, which is not a cut.
        enc = "-c:v libx264 -preset ultrafast -pix_fmt yuv420p".split()
        ff("-f", "lavfi", "-i", f"color=black:s={W}x{H}:r=30", "-vf", "drawbox=c=white:t=fill:enable='gte(n,15)'", "-t", 1, *enc, self.d / "cut.mp4")
        ff("-f", "lavfi", "-i", f"color=white:s={W}x{H}:r=30", "-vf", "fade=in:0:30", "-t", 1, *enc, self.d / "dawn.mp4")
        png(self.d / "left.png", 108, 192, lambda y: bytes([255]) * 54 + bytes(54))     # a person over the left half
        def said(clip, mask, *times):
            r = subprocess.run([TOOL, self.d / clip, "warm", self.d / f"warn-{os.urandom(3).hex()}.mp4", "--word-bottom", "700",
                                "--test-mask", self.d / mask, *times], capture_output=True, text=True, timeout=60)
            self.assertEqual(r.returncode, 0, r.stderr)
            return r.stdout
        self.assertIn("the picture cuts at 0.50 s while", said("cut.mp4", "m0.png", "--start", "0.2", "--end", "0.9"))
        for clip, *times in ("cut.mp4", "--start", "0", "--end", "0.5"), ("cut.mp4", "--start", "0.5", "--end", "0.9"), ("dawn.mp4", "--start", "0", "--end", "0.9"):
            self.assertNotIn("LOOK", said(clip, "m0.png", *times), (clip, times))
        # The word is centred, so half the frame is half its space.
        half = said("dawn.mp4", "left.png", "--start", "0", "--end", "0.9")
        share = int(re.search(r"people cover about (\d+)%", half)[1])
        self.assertTrue(49 <= share <= 51, half)
        self.assertIn("about 100%", said("dawn.mp4", "m255.png", "--start", "0", "--end", "0.9"))

    def test_other_sizes(self):
        ref = ink(self.run_tool("black.mp4", "ship", mask="m0.png", bottom=900, dump=True)[1][0::4], W, H)
        shape = (ref[2] - ref[0]) / (ref[3] - ref[1])
        for clip, w, h in ("small.mp4", 720, 1280), ("wide.mp4", 1920, 1080):
            l, t, r, b = ink(self.run_tool(clip, "ship", mask="m0.png", bottom=900, dump=True)[1][0::4], w, h)
            self.assertTrue(w * LEFT / W <= l and r <= w * RIGHT / W and h * 270 / 1920 <= t and b <= h * 1248 / 1920)
            self.assertAlmostEqual((r - l) / (b - t), shape, delta=0.05)

    def test_same_video_and_sound(self):
        clip = self.d / "blocks.mp4"
        # A phone's uneven frame times, 29.97 fps, and HEVC, as well as the plain clip.
        ff("-f", "lavfi", "-i", "color=gray:s=360x640:r=30", "-t", 1, "-vf", "settb=1/600,setpts=PTS+mod(N\\,3)*0.004/TB", "-fps_mode", "passthrough",
           "-enc_time_base", "1/600", "-video_track_timescale", 600, "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", self.d / "vfr.mp4")
        ff("-f", "lavfi", "-i", "color=gray:s=360x640:r=30000/1001", "-f", "lavfi", "-i", "sine", "-t", 1, "-c:v", "libx265", "-x265-params", "log-level=none",
           "-tag:v", "hvc1", "-pix_fmt", "yuv420p", "-c:a", "aac", self.d / "hevc.mov")
        ff("-i", clip, "-c:v", "copy", "-c:a", "pcm_s16le", self.d / "pcm.mov")
        for name in "blocks.mp4", "vfr.mp4", "hevc.mov", "pcm.mov":
            with self.subTest(clip=name):
                before = hashlib.sha256((self.d / name).read_bytes()).digest()
                out = self.run_tool(name, "ship", mask="m128.png", bottom=900)
                self.assertEqual(hashlib.sha256((self.d / name).read_bytes()).digest(), before)
                want = "stream=codec_name,width,height,r_frame_rate,nb_read_frames,duration,color_space,color_transfer,color_primaries"
                a, b = (probe(p, want, "-count_frames", "-select_streams", "v")["streams"][0] for p in (self.d / name, out))
                self.assertAlmostEqual(float(a.pop("duration")), float(b.pop("duration")),
                                       delta=0.01 if name == "vfr.mp4" else 0.002)    # uneven clips: the last frame's hold time can differ slightly
                if "color_space" not in a: b = {k: v for k, v in b.items() if not k.startswith("color")}
                self.assertEqual(a, b)
                times = [[float(f["pts_time"]) for f in probe(p, "frame=pts_time", "-select_streams", "v")["frames"]] for p in (self.d / name, out)]
                self.assertEqual(len(times[0]), len(times[1]))
                if name == "vfr.mp4": self.assertGreater(len({round(y - x, 3) for x, y in zip(times[0], times[0][1:])}), 1)
                for x, y in zip(*times): self.assertAlmostEqual(x, y, delta=0.0005)
                if name != "vfr.mp4":
                    sound = [float(probe(p, "stream=duration", "-select_streams", "a")["streams"][0]["duration"]) for p in (self.d / name, out)]
                    self.assertAlmostEqual(*sound, delta=0.025)           # one AAC packet is 0.023 s
                if name in ("blocks.mp4", "hevc.mov"):                    # AAC is copied, so decoded samples are identical
                    self.assertEqual(*(ff("-i", p, "-map", "0:a", "-f", "md5", "-") for p in (self.d / name, out)))
        self.assertEqual(list(self.d.glob(".behind-text*")), [])

    def test_rotation(self):
        for turn in 90, 180, 270:
            with self.subTest(turn=turn):
                src = self.d / f"turn{turn}.mp4"
                out = self.run_tool(src.name, "ship", mask="m255.png", bottom=900)
                shape = "stream=width,height:stream_side_data=rotation"
                a, b = (probe(p, shape, "-select_streams", "v") for p in (src, out))
                self.assertEqual(a["streams"], b["streams"])
                self.assertEqual(abs(b["streams"][0]["side_data_list"][0]["rotation"]), min(turn, 360 - turn))
                px = self.pixels(out)
                for i, colour in enumerate(BLOCKS):                       # still upright and not mirrored
                    p = ((320 + 640 * (i // 2)) * W + 270 + 540 * (i % 2)) * 3
                    for got, want in zip(px[p:p + 3], colour): self.assertAlmostEqual(got, want, delta=6)
                # The word is upright too: same pixels as on the clip that was never turned.
                turned = self.run_tool(src.name, "ship", mask="m0.png", bottom=900, dump=True)[1]
                plain = self.run_tool("blocks.mp4", "ship", mask="m0.png", bottom=900, dump=True)[1]
                same = sum(abs(x - y) <= 4 for x, y in zip(turned[::101], plain[::101]))
                self.assertGreater(same, 0.995 * len(turned[::101]))
                px = self.pixels(self.run_tool(src.name, "ship", mask="m0.png", bottom=900))
                same = sum(abs(x - y) <= 12 for x, y in zip(px[1::303], plain[1::404]))
                self.assertGreater(same, 0.98 * len(px[1::303]))

    def test_refusals(self):
        kept = self.d / "kept.mp4"; kept.write_bytes(b"mine")
        r = subprocess.run([TOOL, self.d / "black.mp4", "word", kept], capture_output=True, text=True)
        self.assertNotEqual(r.returncode, 0); self.assertIn("already exists", r.stderr); self.assertEqual(kept.read_bytes(), b"mine")
        source = (self.d / "black.mp4").read_bytes()
        self.assertNotEqual(subprocess.run([TOOL, self.d / "black.mp4", "word", self.d / "black.mp4"], capture_output=True).returncode, 0)
        self.assertEqual((self.d / "black.mp4").read_bytes(), source)
        for trc in "arib-std-b67", "smpte2084":
            ff("-f", "lavfi", "-i", "color=gray:s=360x640:r=30", "-t", 0.2, "-c:v", "libx265", "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1", "-x265-params",
               f"log-level=none:colorprim=bt2020:transfer={trc}:colormatrix=bt2020nc", "-color_primaries", "bt2020", "-color_trc", trc, "-colorspace", "bt2020nc", self.d / f"{trc}.mov")
            self.assertIn("HDR", self.run_tool(f"{trc}.mov", "word", mask="m0.png", bottom=700, ok=False))
        self.assertIn("too long", self.run_tool("black.mp4", "internationalization", mask="m0.png", bottom=700, ok=False))
        for bad, extra, why in ("a / b / c", (), "two lines"), ("a /", (), "empty"), ("a / b", ("--front", "c"), "not both"), ("a", ("--second", "0.1"), "second part"), \
                ("a", ("--start", "0.2"), "faded in"), ("a", ("--end", "9"), "after the clip ends"), ("a / b", ("--start", "0.2", "--second", "0.1"), "before --start"), ("a", ("--start", "-1"), "time"):
            self.assertIn(why, self.run_tool("black.mp4", bad, *extra, mask="m0.png", bottom=700, ok=False))
        self.assertIn("digit", self.run_tool("black.mp4", "3x", mask="m0.png", bottom=700, ok=False))
        self.assertIn("no character", self.run_tool("black.mp4", "字", mask="m0.png", bottom=700, ok=False))
        self.assertIn("wall", self.run_tool("black.mp4", "word", mask="m255.png", ok=False))
        self.assertIn("No person", self.run_tool("black.mp4", "word", ok=False))          # real Vision, empty picture
        self.assertEqual(list(self.d.glob(".behind-text*")), [])


if __name__ == "__main__":
    unittest.main()
