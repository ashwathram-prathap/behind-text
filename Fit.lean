/-
A model of where behind-text.swift puts the text, up and down (the part that starts "Where the text goes").

Read this first. These are proofs about a MODEL, written by reading the Swift. Nobody has checked the model against
the compiled tool: it was written on a machine that cannot build the Swift. It uses whole numbers (any fixed
sub-pixel unit), so it says nothing about rounding in floating point. It covers the text at rest, not the entrances,
the shadow or the picture work.

The names: a = k * block.height (height of the whole text block), c = tuckShare * k * lastLine.height,
H = head * 1920 (top of the hair), wall = H - safeTop.
The Swift picks k so that  a ≤ wall + tuck  and  a - c ≤ wall  (both, through `min`), or a ≤ wall when the last line
has a tail, or a ≤ b - safeTop with --word-bottom b; and bottom = min safeBottom (H + min tuck c).

Checked with Lean 4.32.0: `lean Fit.lean` prints the axioms each theorem uses and no errors.
-/
theorem tucked_top_in_safe_area (H safeTop tuck a c wall : Int)
    (hwall : wall = H - safeTop) (h1 : a ≤ wall + tuck) (h2 : a - c ≤ wall) :
    safeTop ≤ (H + min tuck c) - a := by
  omega

theorem tail_top_in_safe_area (H safeTop a wall : Int) (hwall : wall = H - safeTop) (h : a ≤ wall) :
    safeTop ≤ H - a := by
  omega

theorem word_bottom_top_in_safe_area (b safeTop a : Int) (h : a ≤ b - safeTop) : safeTop ≤ b - a := by
  omega

/-- With the clamp `bottom = min safeBottom (...)` the top stays in the safe area as long as the block is no taller
than the safe area itself (true for this font: two lines of 195-unit capitals are at most about 560 units). -/
theorem clamped_top_in_safe_area (H safeTop safeBottom tuck a c wall : Int)
    (hwall : wall = H - safeTop) (h1 : a ≤ wall + tuck) (h2 : a - c ≤ wall) (hsmall : a ≤ safeBottom - safeTop) :
    safeTop ≤ min safeBottom (H + min tuck c) - a ∧ min safeBottom (H + min tuck c) ≤ safeBottom := by
  omega

/-- Both bounds on k are needed (the comment there says "either"): with only the first, the top can leave. -/
theorem first_bound_alone_is_not_enough :
    ∃ H safeTop tuck a c wall : Int, wall = H - safeTop ∧ a ≤ wall + tuck ∧ ¬ (safeTop ≤ (H + min tuck c) - a) :=
  ⟨700, 270, 90, 520, 10, 430, by decide⟩

/-- Sideways: a line of width w ≤ 900 centred on 540 stays inside the 65..1015 safe area (w2 = half width). -/
theorem centred_line_in_safe_sides (w2 : Int) (h0 : 0 ≤ w2) (h : 2 * w2 ≤ 900) : 65 ≤ 540 - w2 ∧ 540 + w2 ≤ 1015 := by
  omega

/-
Which frames the warnings name, with --end given, in exact arithmetic with whole ticks: t = frame time, f = first,
d = --end, h = half a frame ≥ 0.  drawn := f ≤ t ∧ t < d - h;  listed := f ≤ t ∧ t < d.
The Swift also allows 0.000001 s of slack on "drawn", which this leaves out.
-/
theorem drawn_implies_listed (t f d h : Int) (hh : 0 ≤ h) (hd : f ≤ t ∧ t < d - h) : f ≤ t ∧ t < d := by
  omega

theorem listed_not_drawn_iff (t f d h : Int) :
    ((f ≤ t ∧ t < d) ∧ ¬ (f ≤ t ∧ t < d - h)) ↔ (f ≤ t ∧ d - h ≤ t ∧ t < d) := by
  omega

#print axioms tucked_top_in_safe_area
#print axioms tail_top_in_safe_area
#print axioms word_bottom_top_in_safe_area
#print axioms clamped_top_in_safe_area
#print axioms first_bound_alone_is_not_enough
#print axioms centred_line_in_safe_sides
#print axioms drawn_implies_listed
#print axioms listed_not_drawn_iff
