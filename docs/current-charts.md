# Current charts — spec

How to draw a tidal current. Normative: this is the target, whatever any given
codebase currently does. The [scrubber specification](scrubber.md) defines the current detail presentation and its known implementation gaps; it takes precedence for detail marks and motion.

Covers the signed-velocity curve and its annotations, including derived and
online gates. §15 covers the low-resolution surfaces — the list card and the
home-screen widget — which draw the same curve at a size where most of the
marks below cannot fit. The map is out of scope as a surface, but §5 and §6
bind it wherever it shows current state.

---

## 1. A current chart is not a tide chart

A tide reader wants the extremes. High and low *are* the events; the curve
between them is interpolation. Peak height is the number you act on.

A current reader at a **narrows** wants the **equilibrium**. Where the water runs faster than the boat can make way against, max flood at 6.1 kn is context: it says what you are avoiding, not what you are doing. The number you act on is *when the water is slow enough for this boat to get through this pass, and for how long*. That is a **run of time**, and it sits at the zero crossing, not at the peaks. This is the **narrows reading**. A narrows here is any station the boat cannot make way against, whatever its data kind; the derived and online gates of §9 are data kinds, not readings.

A current reader at a **reach** wants the **flow**. Where the station's peaks stay within what the boat can make way against, the peaks and their direction are the events: a paddler crossing a shipping channel plans around the ebb that carries them to the far shore, and around the same ebb kicking up a race if the wind turns against it. Slack there is the moment the help stops, and the window is only the stretch where the current does not matter. This is the **reach reading**.

Which reading applies is a fact about the station and the boat, not about the reader, and one number decides it everywhere: the ramp's **make-way anchor** (§6.3), the speed at which the boat can no longer make way against the water. A station whose peak stays under the anchor is a reach. One whose peak reaches or passes the anchor is a narrows; at exactly the anchor the boat is already not making way. The same chart draws both; what changes is which marks lead (§5.1).

The reading is decided once per station from the station's model, never from the loaded span, per peak or per day: the strongest peak the model produces across the calendar year the model is built for, recomputed only when the model is replaced. A year holds every spring and the perigean ones, so two devices class a station alike on any date and the strip never changes its rows as the reader scrolls. An online gate has no model, only a fetched window anchored on the picked date, so it keeps the narrows order and its maxima stay in the schedule. A derived gate has no magnitude and keeps the narrows order (§9). The reader's threshold takes no part: it is their limit on the water, not the boat's, and a stronger boat moves the anchor (§6.3 rule 7), not the threshold. At a narrows, a day whose ebb the boat could ride keeps that ebb in the table.

Favorable is not something the chart can know. Whether an ebb helps depends on the route, the wind, the sea state and the reader's own judgment, so the chart states magnitude and direction and leaves the valence to the reader (§6.5). Our judgment lives in words and defaults, in the readout and the threshold, where the reader can disagree with it (§4.2, §4.3). The table under every chart holds the plain prediction they fall back to (§13).

This inverts figure and ground at a narrows. On a tide track the curve is the subject and the axis is reference. On a current track at a narrows **the band around zero is the subject** and the curve is what intrudes into it. At a reach the curve is the subject again, and the band is reference. The threshold lines, at a station that has them (§7.4), still draw where the reader's number puts them (§7.3). It is the reader's threshold, not the make-way anchor, that sets their position, so only a day whose peak stays inside that threshold pins them near the plot edges; at a 2 kn reach with the default threshold they sit well inside, and that is a true reading of the reader's own limit.

Everything below follows. It is also the standing review question: **any rule
that arrived from the tide track is suspect until re-argued here.** The two
tracks can share geometry, a strip, a palette. They do not share a thesis.

The plainest test of whether a chart obeys this: the reader should be able to answer *can I go, and when* without reading a single speed number, where *go* includes going with the water.

---

## 2. Quantities and signs

**Signed velocity**, knots, along the station's flood axis. A scalar, not a
vector: the y-axis is the component along that axis, and cross-axis flow is not
drawn.

- `> 0` — **flood**, toward the station's flood bearing
- `< 0` — **ebb**, toward the station's published ebb bearing, which is near but not always the flood's reciprocal (Dodd Narrows floods at 355° and ebbs at 155°)
- `0` — the slack instant

Sign is phase, never magnitude. Magnitude is the water's speed; the flood axis is a fixed bearing, and the direction is where the water flows at the instant read.

The chart draws the along-axis component only. The readings beside it (the lead, the list card, the widget, the complication and the watch) show the full vector's speed and direction from the kit, with the published flood or ebb bearing chosen by sign where a station has no minor-axis data. Cross-axis flow is read, not drawn. Scrubber §9.2 holds the reading rule. The map pin uses the full vector speed for its colour and reading and the vector direction for its arrow; a one-axis or subordinate station uses its published flood or ebb bearing.

This model assumes a **rectilinear** station — a pass that reverses between two
roughly opposed bearings. It is a lie at a rotary station, where the direction sweeps
through 360° and there is no axis to project onto. See §10.

Three things that must never be conflated, in prose, labels, or names:

| Term | Is | Duration |
|---|---|---|
| **slack** | the full current vector reaches zero | an instant |
| **slack window** | the run where full current speed is at or below the comfort threshold | minutes to hours |

A same-direction lull can be a window without containing a slack event. A rotating current with cross-flow is not slack when only its flood/ebb component crosses zero.

A slack window is not slack either. The threshold is the reader's boat, and
at a weak station a 0.5 kn window can hold a whole flood, maximum included.
Inside the window the water is still flooding or ebbing, and the chart says
so. Slack is the zero-current instant, independent of the comfort-current setting.
There is no positive slack-speed cutoff.

**This distinction is a predicate, not a rendering choice.** See §6.1: it holds
identically on every surface.

---

## 3. The threshold

The threshold is the single number that says what this chart considers workable
water. **Three marks derive from it**: the position of the threshold lines, the
extent of the inked run, and the baseline the speed fill starts from. One
number, so they cannot drift apart.

It prints **once**, next to the window's duration — `for 41m @ 0.5 kn`. Not on
the strip. One statement of a constant is information; six a day is texture.

### 3.1 Global, plus a per-station delta

The threshold is not a property of the boat alone. What matters is not the speed
when you arrive but **how fast the water builds while you are in there**.

Sechelt Rapids goes from workable to unmanageable in minutes. A 0.5 kn threshold
there buys a window whose edges are cliffs: being ten minutes late is a
categorically different event than being ten minutes late at a lazy pass, where
the same threshold gives you a shoulder on both sides and lateness costs a
little adverse current rather than the transit.

So: **one global value for the boat, plus a saved per-station delta.** A
per-station override is effectively *a mode for that station* — a pass you
will only run at true slack, versus an open channel you will push through at
2 kn. It sets the reader's limit for that station's window; it never changes
the station's reading, which the make-way anchor alone decides (§1).
The station remembers its delta.

**Every surface keys off the effective value** — chart, countdown, schedule, map
pin, notifications, share card. The effective threshold is one lookup, never a
global constant read directly at a call site.

Settable range 0.1–10 kn, default 0.5, or Off at 0: no window anywhere, only
the zero instant, and a slack-window alert fires at each slack (#821). Where a surface genuinely cannot ask (a
public page with no settings), it ships the same default the settable version
uses — a reader comparing two of our surfaces for the same station on the same
day must not see two different windows.

### 3.2 What the threshold is allowed to be uncertain about

The threshold and the ramp anchors are **visual encodings, not computed hazard
calls**. An anchor wrong by half a knot shifts a colour, or which marks lead (§1), not a decision about the water. That is
why estimated values may ship flagged rather than blocking on a source. The
moment a number starts driving an alert or a go/no-go statement, it stops being
an encoding and this latitude ends.

---

## 4. Slack windows

The window is the subject at a narrows. Every rule here exists to keep it from over-claiming.

The countdown questions below are the narrows reading's. At a reach the question is *when does it turn*, and the slack instants on the axis already answer it. The window still draws there: the threshold is the reader's number, and the chart does not withhold it on a guess about what they need. A reader who finds the default window noise at a reach raises that station's threshold (§3.1). Until the per-station delta ships the threshold is global, so raising it widens every narrows' window too, and turning the window off is global as well.

1. **Endpoints are the interpolated ±threshold crossings**, never the nearest
   sample. At a fast gate a 10-minute sample lands a long way from the edge, and
   the error is always in the dangerous direction.
2. **Measure full current speed against the comfort threshold.** A run may contain zero, one, or several true zero-current events.
3. **Touching or overlapping windows are one run.** A run containing one slack labels its opening; a continuous run containing several slacks labels each exact slack instead.
4. **A window narrower than the sample step is not a window.** Draw the slack
   instant instead (§5.3).
5. **Show the time remaining, not the original length.** An already-open window
   must not claim its full run.
6. **Count down to the window opening, not to the slack instant.** The narrows
   question is *when can I be there*. The window brackets the slack, so it is
   often already open — then the answer is `now`.
7. **Window entry and exit are scrub snap targets**, alongside the peaks and sun
   events. They are the moments a planner is actually aiming at.

### 4.1 An unbounded window is not a countdown

A window whose endpoint is the **series boundary** rather than a crossing has
not been measured — it has been clipped by the frame. Treat it as unbounded.

An unbounded window must never be rendered as a duration. `for 173h 27m` is a
sampling artifact reported as a fact. Say what is true instead: *under 0.5 kn
all day*, or *no closing edge in this window*.

Same family as: a slack outside the sampled series has no measurable window
(§8.7), and a window open at the frame edge is real water with no visible end
(draw it to the edge, never draw a closing edge the data does not support).

### 4.2 Do not merge windows, and do not summarise runs of them

A curve wandering 0.4–1.1 kn will split one obviously-transitable night into two windows over a 0.6 kn excursion.

**The definition does not absorb this.** The water genuinely exceeded the limit; hiding that inside the predicate makes the chart lie in the other direction, and lie *silently*: the reader loses the excursion instead of seeing it and judging it. A merge tolerance would also be a second arbitrary constant, invisible to the user, and **itself per-station**: a 0.6 kn blip at a lazy channel is nothing, while at Sechelt it means the water is already accelerating and you have minutes.

**Neither does the readout.** A summary such as *~5h, 1.1 kn blip midway* needs a rule for which excursions count as blips, and that rule is the same hidden constant in words. So the window function returns exactly what it measured, the readout walks the windows and slacks one stop at a time ([scrubber](scrubber.md) §10), and the drawing does the work: the two window strokes, the slack marks between them and the excursion's own height on the curve show the reader the run and how far over it went (§4.3). The interpretation is theirs.

Summarising a run is planning analysis. An assistant could do it later, on request, once the person has said they are planning a passage: it can weigh a 0.6 kn excursion at a lazy channel against one at Sechelt because it can ask, and the reader can disagree with its words. Until we know that, nothing in the chart or its readout groups windows on their behalf.

### 4.3 The reader must be able to overrule the chart

The general rule behind §4.2, and the sharpest test of any window mark.

A binary render of an arbitrary constant looks like a physical boundary. If the
chart says *no* and the water was 0.1 kn over, the reader needs to see **how far
over** — otherwise the only judgement they can make is to trust or ignore the
mark entirely.

This is the argument for threshold lines over a filled region (§7.2), and
against any mark that resolves the threshold to a yes/no without also showing
the margin. At a station with cross-flow, which has no lines (§10), the lead's
full speed is what shows the margin.

### 4.4 Direction within the window

The window is not symmetric and must not be drawn as if it were.

A flood→ebb window and an ebb→flood window are different transits. You enter one
with the water still pushing you one way and leave it with the water pushing the
other. Which half you are in determines whether the direction is carrying you into the
pass or out of it, and whether being late means fighting the water or being
flushed through. For a pass with a dogleg, or an exit into a different body of
water, this is often the whole decision.

The chart owes the reader the **direction on each side of the reversal**, not just the
run's extent. Showing that a window exists and how long it lasts, and leaving
the reader to recover direction from the curve's slope, is doing three quarters
of the job.

State the bearing; do not mime it (§6.4).

---

## 5. Marks and hierarchy

### 5.1 The order of loudness

At a narrows:

1. **The window** — the run, and the threshold lines that give it scale where they draw (§7.4)
2. **The peaks** — context: what you are avoiding
3. **Everything else**

At a reach, the peaks join the first rank:

1. **The peaks and the window** — the peaks are events: the flow the reader is riding or waiting out, and its direction; the window is the stretch where the current does not matter
2. **Everything else**

The make-way anchor picks the order (§1). A mark that inverts the narrows order at a narrows re-teaches the tide-chart reading the whole chart exists to undo. Peaks earn their place at a narrows because they say how bad the alternative is; they must not out-shout the thing the reader came for. At a reach they are the thing the reader came for, and the window is still drawn because it is the reader's number. The promotion is carried by one mark, the maximum-time row (§5.4.1), which gives each peak an axis time the way the window's opening has one; the window's own marks do not change between the readings, and the chart does not claim the peaks out-shout them.

### 5.2 The window gets two marks, because it makes two claims

- **The threshold lines** — the limit made visible everywhere at once, so the
  reader can check any moment against it. They claim nothing about time. They
  do not draw at a station with cross-flow, where the curve cannot be checked
  against them (§10).
- **The inked run** — when it is actually happening: the curve itself,
  overdrawn in blue between the crossings, and in the go colour across the
  slack inside it. Outside every window the line is the ramp's yellow floor,
  including water above the comfort limit (§6.1).

Drawing the run **on** the water rather than behind it is what stops it
over-claiming. A peak rising past the threshold breaks the run, and two windows
become comparable by length alone — which a mark whose height followed the
curve's steepness was not. A mark drawn behind the curve will eventually
disagree with the curve; one drawn on it cannot.

### 5.3 The window is the mark

Slack is the zero crossing. It is a mathematical point, and a point is not
something you can transit *at*. If the window and its threshold are the true
value, marking the instant adds a competing focal point that carries no
decision — an "interesting moment," like a peak, but without the peak's
justification.

A true zero inside the sampled series is retained even when its window cannot be measured. A major-axis reversal with nonzero cross-flow need not enter the comfort window. A window too narrow to draw as a run is not drawn. Slack has no duration: a short go-colour stroke centred on the zero instant marks it, with or without a window. The stroke's width is a rendering minimum, not a span of slack water. A current that never reaches zero has no slack. (Derived-gate presentation is specified in §9.)

Slack times still belong in the **schedule table** (§13). A table is where
absolute times belong; the chart is not a table.

### 5.4 Peaks are context at a narrows and events at a reach

**No dot, at either.** At a narrows a peak or trough is context — what the window is measured against — and a dot would make it a point of interest, which is the tide-chart reading this whole chart exists to undo. The speed and the **true bearing arrow** for the direction hang below a velocity crest and above a trough, following the curve's approach, styled as context, not as the event.

At a reach the peak is the event (§1). What makes it one is its **time on the axis** (§5.4.1, §5.5), not a focal point on the curve: the ramp's colour already carries the magnitude and the label already carries the speed, so a dot would spend a channel on a fact two others hold (§6.4). The speed label and arrow keep their place.

The arrow states the direction. An up/down arrow would only restate which side of zero
the peak already sits on, which is a channel spent on nothing (§6.4).

### 5.4.1 The points of interest

At a narrows, the window's edges are the points of interest. The **opening** of a slack window is the major point: the moment
a planner is aiming at (§4 rule 7). Its time appears on the axis for a window around one slack. A continuous merged window spanning several slacks labels each exact slack instead, even when its opening is visible. The **closing** is the minor point — a lesser mark — until the reader
is inside the window, when it becomes the one that matters: the question has
changed from *when can I be there* to *how long do I have*. A surface that
can count (the widget, the readout) counts down to the closing while inside
the window.

At a reach, the peaks are the points of interest. **Max ebb and max flood times join the axis** alongside the slack times; the window's marks stay as they are. The rule that picks between the two is the make-way anchor (§1): the peak row draws at a reach and is omitted at a narrows, classed once per station from its model as §1 says. At a narrows the peaks stay in the table (§13), where a reader planning around a race goes to find them.

### 5.5 Absolute time has exactly one home per surface

Pick one place per surface where exact clock times live, and put every one of
them there. A chart with times on the events, times in a gutter, and times in
the readout has three homes and they will drift.

Times that leave the chart do not leave the product — the schedule table keeps
its absolute column.

On the detail strip, maximum and minimum ebb and flood times sit on a quiet gray row below the green slack times. Each row thins crowded labels independently. This turning-point row draws under the reach reading and is omitted under the narrows reading (§5.4.1), and whenever the current has no turning events. Same-direction minima keep their speed and direction labels on the strip and station-card curve; the lead, commentary, and schedule name them as minima. Day names and dates follow the event times, with sunrise and sunset sharing the date row and no sun dots while Settings shows them (scrubber §14). Eclipse glyphs sit below the sun times.

Where two labels would collide, **measure the rendered text; never estimate
widths** — a hardcoded estimate stops being true the moment the font changes.
When they would overlap, collapse to one merged range. At typical zoom, merged
is the *common* case, not a smell.

---

## 6. Colour

**Colour is state. Form is kind.** Never colour by station kind, unit, or data
provider.

### 6.1 Green is one predicate everywhere

The go colour means **slack**: the zero instant, shown with a short stroke.
Blue, the curve's own colour, means **slack window**: full current speed is at or below the effective threshold. The run can contain no true slack. Each surface uses SlackwaterKit's shared window calculation, while the map pin is green only at a true zero.

Green is the only reserved meaning on the whole chart. Not "good", not "tide
station", not "rising", and not the slack window.

### 6.2 The speed ramp: shape auto-fits, colour is absolute

An auto-fitted plot does not merely fail to convey magnitude — **it removes
it.** A 16 kn gate and a 3 kn pass draw the identical picture, the printed
number becomes the only carrier, and the drawing beside it is actively
equalizing.

The resolution is a division of labour:

- **Shape auto-fits.** That is what keeps a quiet station legible.
- **Colour is absolute.** It carries the magnitude the geometry gave up.

**A gradient keyed to plot position is the original defect returning through the
transfer function.** If the day's peak always renders as the reddest thing on
screen, the ramp has become another auto-fit and the chart is equalizing again.

### 6.3 The ramp's constraints

1. **Absolute, capability-anchored, hard-coded.** Anchors say what you can still
   do about the water, not what percentile the station is in — the move Beaufort
   makes. Deriving a ceiling from whatever stations are on the device makes the
   same colour mean different speeds on different devices, which is the absolute
   scale gone. Values above the ceiling clamp; *beyond the top of the scale* is
   not a distinction worth resolving.
2. **Quantile and linear-to-max domains are both wrong.** A linear 0→max
   compresses most stations into the bottom third. A ceiling set at a moderate
   speed makes every fierce pass identical to every other.
3. **No green, at any stop.** A ramp that passes through green puts a second,
   opposite meaning a few hundred points from the mark that means *go*. This is
   the specific reason it is not a rainbow.
4. **Starts at the threshold, never at zero, and its stops are named for capability.** Under the threshold the reader chooses. The measured current's line is the ramp's yellow floor outside every slack window and blue inside one (§6.1). The floor runs to the **make-way anchor**, 3 kn today, around where a paddled craft can no longer make way against the water: with the current there is no turning back and against it there is no progress. Above it the thread warms, reaching full orange at 8 kn and red at 12 kn. The make-way anchor and the 8 kn stop are estimates that want a source (§3.2); 12 kn is the ceiling of the paddled-craft scale, and a per-vessel anchor rescales it (rule 7). The colour does not jump at the make-way anchor, so a 2.9 kn peak and a 3.2 kn peak look alike, and the reading they pick (§1) shows in the axis rows, not in the ramp. None of these stops says good or bad; they say what the boat can do, which is true whether the water is with it or against it.
5. **Luminance should climb monotonically** across the ramp — that is what makes
   it survive greyscale and Reduce Motion, and what preserves rank order. A ramp
   that descends in luminance across part of its range makes mid speeds *harder*
   to rank than the extremes; if the full span is wanted, run light → saturated
   → dark rather than doubling back.
6. **Watch the green-beside-yellow adjacency.** Green survives partly by sitting
   against a dark ground at maximum separation. Putting the go colour next to a
   yellow ramp floor spends that margin, and green/yellow is the deuteranopia
   trap. Slack sits inside its blue window, never against the yellow, and joins
   the blue without a break. Where it does meet the yellow, with the window
   off, every go stroke keeps a halo break at its ends and every go dot its halo.
   The reading's word, Slack against Flooding or Ebbing, carries the same fact
   in text.
7. **The anchors array is where a per-vessel limit eventually lands.** Structure
   the domain as one array so that door stays open. A sea kayak, a sailboat and a motor vessel make way against different water, so the make-way anchor is a property of the vessel. A per-vessel anchor replaces the 3 kn stop and keeps the array increasing, so the stops above it move up with it; the scale stays absolute for that vessel and reads the same on every device its reader uses. Rule 1 forbids a ceiling derived from the device, not one the reader chose for their boat. The reach reading (§1), the order of loudness (§5.1) and the peak-time rule (§5.4.1) all key off that one anchor and move with it, never off a second constant.

### 6.4 Channel economy

**Do not spend a channel on a fact another channel already carries.**

Hue came off direction because hue was strictly redundant with y-position: the
fills were clipped to the zero line, so one hue could only ever render above it
and the other below. Direction was being said twice while magnitude had no
channel at all.

The same test kills tiled arrows sweeping along the curve: on a speed-versus-time
chart a diagonal reads as **rate of change**, not as NE. An arrow that follows
the curve's slope encodes nothing. If direction needs to be legible from the
fill area rather than only from a dot, **state the cardinal** — a large, dim
`NE ↗` inside each flood lobe and `SW ↙` inside each ebb lobe, under the curve
stroke, skipped when the lobe is too narrow to hold it.

**Motion is not a channel.** A monotonic-luminance ramp is already the
greyscale-safe carrier, so motion would be a third redundant encoding with a
Reduce Motion problem attached.

### 6.5 The ramp states commitment, not hazard

The ramp says how far the water has the boat, never whether that is good. A 3 kn current the boat cannot make way against is a fact whether it is with the boat or against it: with it, there is still no turning back. Whether that commitment is the plan or the problem depends on the route, the wind and the sea state, which the chart does not know, so it never colours a current as favorable or adverse. The direction stated beside the lobe (§6.4) is what lets the reader decide that for themselves.

Prose about the ramp, in the spec and in the app's reading text, keeps to the same claim: what the boat can do, not what the reader should do.

The ramp is an always-on encoding, and an always-on encoding is never self-explanatory. It does not replace the numbers. The printed peak speed is the day-one carrier for a reader who has never seen this chart before, and it stays.

### 6.6 Contrast

Ink drawn **on** the fill picks its colour from the ramp position, not from its
offset off the zero line — the auto-fit means a quiet station puts a label deep
inside a dark fill just as a violent one puts one inside a bright fill.

**No contrast floor is applied to the fill itself.** WCAG 1.4.11 governs
graphics *required* to understand the content: the shape is carried by the curve
stroke, the flood-side fill and any threshold or zero lines, and the magnitude redundantly by the printed numbers.
The fill is the enhancement, not the requirement — a near-invisible low end
correctly reads as "almost nothing is happening."

---

## 7. Geometry

### 7.1 The fit

Symmetric about zero; the zero line is the vertical centre of the plot. Symmetry
is not cosmetic — an asymmetric fit makes flood and ebb look like different sizes
when they are not.

The axis stays signed, so zero divides flood from ebb and the `+`/`−` are
load-bearing. At a station with cross-flow, crossing zero is not slack (§10). Ticks are symmetric and speak the reader's selected
unit while the curve keeps its physics in knots. Where a surface draws axis
ticks, the ±threshold value is labelled as its own pair and excluded from the
round ticks so it never prints twice. The detail strip has no axis labels and
draws the pair unlabelled: the threshold is the reader's own number, set in
Settings, and §3 prints it once beside the window's duration
([scrubber](scrubber.md) §12.3).

### 7.2 Lines, not a filled region

The threshold mark is **two lines**, not a filled band.

A filled region's height is `plot half-height × threshold ÷ peak`, so it swings
by an order of magnitude with the station's own peak: at a station whose day
never exceeds the threshold it is 95% of the chart, and at a 16 kn gate it is a
few points tall and invisible. **It fails at both ends of the exact distribution
the chart has to cover.** Lines are legible at every point of that range.

The general rule: **the mark must be proportional to the fact it reports.** A
mark that degrades at the extremes of its own domain is the wrong mark, however
well it reads in the middle.

### 7.3 Where the lines land is itself the reading

A free property, and half the value of §7.2. Because the curve auto-fits, the
lines' position encodes the day's magnitude in geometry:

- lines near the plot edges — the whole day is inside the limit
- lines pinched toward the centre — the window is a knife edge

This recovers in position what the auto-fit gave up, in a channel that costs
nothing and works in greyscale. A station with cross-flow goes without it (§7.4):
its peak labels carry the day's magnitude.

### 7.4 Drop the zero stroke when the threshold lines are drawn

At a violent station the threshold lines land within a few points of zero. Three
near-coincident strokes are a smear, and the pair's centre *is* zero. The zero
line draws only for a reader who turned the slack window off.

The threshold lines need a curve that is the water's full speed. A station whose
model has cross-flow draws neither them nor the zero line, whatever its rotary
class (§10): a dotted line then always means the reader's limit, unless they
turned the limit off.

### 7.5 Labels and edges

- **Drop events near the frame edge; do not clip them.** The fill fades over the
  outer few percent, so a label landing there annotates a curve the reader can
  barely see and looks broken. The frame edge is arbitrary; the label is not
  worth defending.
- **Fade the fill at the frame edges.** A hard vertical cut reads as a rendering
  fault.
- **Chart labels do not scale with Dynamic Type** while the geometry around them
  is fixed points. Text scaled inside fixed-point geometry degrades by
  *overprinting the chart*, not by wrapping. Making labels scale means making the
  geometry scale — a chart-layout change, not a font swap. Do not do half of it.
- **A calendar day is not 86,400 seconds.** Anything meaning *a day* goes through
  a calendar with its timezone set; a window spanning a DST transition is 23 or
  25 hours.

---

## 8. Edge cases

Each of these is a real reading.

**8.1 The whole day inside the limit.** No excursion anywhere. The tide-chart
instinct handles this worst, because there is no "event" — and it is arguably
the most useful thing a current chart can say. The lines pin near the plot edges
and say it geometrically (§7.3), except at a station with cross-flow, which has
no lines and says it by drawing blue all day; the readout says it in words (§4.1). Watch for
threshold-derived marks escaping the plot: a threshold above the fitted maximum
can pin to the plot edge, reading as a boundary that is not one, or render
off-canvas and make dependent geometry — clip regions, gradient endpoints —
degenerate or inverted.

**8.2 Threshold just above the fitted peak.** Same root cause, less extreme.
Handled by 8.1, not separately.

**8.3 A window shorter than the sample step.** A violent gate stepped over by
the sampling interval. Measured on the line between the samples either side
of the crossing, widened to hold the slack instant when the event search puts it outside that line's band, and drawn as a short slack stroke when narrower than one (§5.3). The *events* still resolve,
because crossings are interpolated rather than looked up among the samples —
this is why §4.1's interpolation rule is not an optimisation.

**8.4 A shallow excursion mid-window.** Two windows, drawn and walked as two
(§4.2). Do not merge in the predicate, and do not summarise them in the readout.

**8.5 A local max that never crosses zero.** An extremes finder will hand you a
local maximum in the middle of an ebb. That is the ebb weakening, not a turn,
and labelling it a max misdescribes the day. A flood max must be positive, an
ebb max negative — filter on sign, not on the extremum.

**8.6 Exact-zero samples.** Official series contain them. A zero preceded by a
nonzero sample *is* the crossing; a run of consecutive zeros is one crossing,
not several. Exclude exact zeros when picking a run's peak.

**8.7 Events scanned wider than the series drawn.** Events are typically scanned
with a pad beyond the visible window while the drawn points are clipped to it. A
padded crossing can then walk the series' trailing sub-threshold run and return
a window lying entirely before itself. A crossing outside the sampled series has
no measurable window; return nothing.

**8.8 A prediction API that snaps to a grid.** A point-query API may snap to a
coarse grid, so sampling it in a loop returns a staircase — and scanning a
staircase for turning points invents an extreme at every plateau edge. Use the
predictor's own timeline API.

**8.9 Two charts on one page.** Shared element ids across two instances (a phone
layout and a desktop one, one hidden) make the second reference the first's
definitions, which sit in a hidden subtree and paint nothing. **The stroke
survives and the fill silently vanishes**, which is why this is found late. Ids
are per-instance.

**8.10 Luminance masks.** An SVG mask reveals with white and hides with black.
Black stops in a fade mask erase the curve.

---

## 9. When magnitude is unknown

**Never invent a number.**

A derived gate knows slack **times** — a reference port's high or low water plus
a lag, often from cruising consensus rather than a published current prediction
— and knows a flood/ebb **phase**. It does not know speed.

On a derived gate:

- The curve is a schematic ±1 phase shape. The detail uses blue fill fading to clear at zero and a blue curve, with the speed ramp off. Its height never states a measured speed.
- **No speed labels, no threshold lines, no window.** A window is defined in
  knots; without knots there is no window, and drawing one would invent the
  number by implication.
- Known slack instants draw as green dots on the detail strip, with their times on the axis. There is no dashed zero reference line or duration claim; see [scrubber §13.3](scrubber.md#133-schematic-derived-current).
- **No direction arrow.** The gate knows timing and nothing about direction; inventing a
  bearing is the schematic-curve mistake in glyph form. Fall back to a mark that
  claims only phase.
- The readout says **slack timing**, not a speed. The phone's detail and card read `Slack` within 12 minutes of a derived slack (SlackwaterKit `slackWindowMinutes`); the watch reads it from the schematic shape instead, below 0.15 of the ±1 amplitude, roughly 17 minutes either side on a six-hour half-cycle (scrubber §9.4).
- A gate whose accuracy fails validation is **absent, not broken-looking**.
  Shipping a bad prediction with a caveat is worse than shipping nothing.

**Online gates** — real official predictions fetched on demand — are a third
case. Events come from scanning the fetched series (`sampleEvents`: one maximum per sign run and
interpolated zero crossings on 15-minute samples) rather than from the kit's harmonic events,
which find extremes above 0.01 kn prominence and distinguish same-direction minima from maxima by sign and turning direction. A relaxation that never reverses is named `Minimum flood` or `Minimum ebb`; it remains a curve knot, without establishing slack.
Everything in §3–§8 applies unchanged; only provenance differs.

Neither kind has a model to class it by (§1). A derived gate draws no maxima, so it has no maximum-time row; an online gate's fetched window moves with the picked date, so it is not classed from it. Both keep the narrows order, and the online gate's maxima stay in the schedule.

---

## 10. Rotary stations

At an open-water station the direction sweeps through 360° over a cycle rather than reversing between two bearings. **A signed scalar along a flood axis is not a simplification there, it is false**: there is no axis, and "negative" names nothing.

A station is **rotary** when its model's cross-axis flow is a real fraction of its along-axis flow, not merely present: most bundled NOAA harmonic records carry minor-axis constants, and a reversing channel such as Golden Gate publishes a cross-flow that swings the water through other bearings around each turn of the tide while its strongest speed stays near a quarter of the strongest along-axis speed. The measure is the **rotary ratio**: a calendar year's strongest cross-axis speed over its strongest along-axis speed, predicted with the record's own constituent definitions and nodal corrections, and averaged over 2026, 2032 and 2038. Six years apart is close to a third of the 18.6-year nodal cycle, so the mean stands in for the whole cycle: it lands within 0.017 of a seven-year mean over 2026–2044, and no bundled station changes class between the two. A single year will not do: with the model unchanged, a station's ratio moves by as much as 0.17 between nodal years, enough to carry a station across the cutoff on a New Year's Day. The average makes the class a property of the model alone, so every platform classes a station alike, nothing changes as the reader scrolls, and a station changes class only when its model or the cutoff does. slackwater-database computes the class and publishes it with each record (openwatersio/slackwater-database#463), and both apps read it there. A subordinate reduces from its reference's major-axis events and is never rotary. A CHS fitted gate and an online gate carry no minor axis, keep the strip, and are not rotary here.

A station whose rotary ratio is 0.55 or more is rotary. Across the bundled NOAA records the ratio runs smoothly from zero to about 0.9, with no gap to put a cutoff in, so the stations on either side set it. Reversing channels and canals stay at 0.47 or below: Glacier Bay Entrance midchannel (`noaa/SEA1003`) 0.47, Turn Point in Boundary Pass (`noaa/PUG1717`) 0.45, Raccoon Strait (`noaa/SFB1212`) and the Chesapeake and Delaware Canal entrance (`noaa/DEB2113`) 0.38, Tacoma Narrows (`noaa/PUG1527`) 0.28, and Golden Gate Bridge 0.46 nm E (`noaa/SFB1203`) 0.26. Open water whose direction sweeps the compass sits well above the cutoff: Waldron Island 1.7 nm west (`noaa/PUG1716`) 0.62, Point No Point 1.8 nm E (`noaa/PUG1607`) 0.67, Olele Point (`noaa/PUG1611`) 0.68, the San Francisco traffic separation buoy (`noaa/SFB1222`) 0.85, and Stellwagen Basin's east end (`noaa/BOS1130`) 0.85. Harbour and river-mouth stations just under it keep the strip, such as Emeryville Marina (`noaa/SFB1218`) 0.53, Miami's Dodge Island turning basin (`noaa/MIH0812`) 0.53 and Fort Caswell at the Cape Fear entrance (`noaa/CFR1625`) 0.50. These figures were checked on 2026-11-30 against the bundled models; `tools/rotary-ratio.mjs` reports the ratio of every listed station with minor-axis constants.

The ratio measures cross-flow across the published azimuth, the axis the strip draws, so it asks how much of the water the strip leaves out rather than whether the water turns. A current that reverses along a straight line set off that azimuth scores high without turning, and its hodograph is a line. Measured against each station's own principal axis in a single-year 2026 check, the stations named above keep their class, but six stations near the cutoff change it, Cape Ikolik in Shelikof Strait (`noaa/KOD0921`) most of all, from 0.49 to 0.65. The azimuth form stays the rule because it is the strip's own measure.

The rotary class does not decide the threshold lines (scrubber §12.3). At any station with cross-flow the strip's curve is a projection while the windows are measured on the full speed, so the curve can sit inside a pair of lines while the water is over the limit. The ratio cannot rule that out: it compares two yearly maxima that can fall months apart, so it does not bound the cross-flow's share at any one instant. Turn Point in Boundary Pass, at 0.45, can run over a 2 kn limit for hours with its curve well inside the lines: up to 3.2 hours at a time in the bundled model's 2027. A test against the reader's threshold would fail at almost every station with cross-flow at 0.5 kn, mostly for minutes near slack (#1089 has the figures), and its answer would change with the setting. So a station whose model has any cross-flow draws no pair, and the window stroke alone marks the window. It draws no zero line in the pair's place either: the same dotted ink would mean the limit at one station and zero at the next, and the curve can cross zero there with the water still moving. With the slack window off the zero line draws at every station, by the reader's choice. The pair draws where the curve is all the speed the model has: a one-axis harmonic station, a subordinate, and a CHS fitted gate, which is fitted to the along-axis flow alone. An online gate keeps the pair as an exception. Its curve is the official speed projected on the flood axis, and leaves out little: in official predictions for 1–12 January 2027, the projection fell short of the full speed by at most 0.53 kn at any online gate, and the longest stretch with the curve inside the pair and the water over the limit was 1.1 hours, at Juan de Fuca East at 1 kn. Most gates had none.

Everyone gets the correct reading and the strip. The strip stays rectilinear on the major axis, and the readings carry the vector: the lead, the card, the table and the schedule show the full speed and direction from the kit's minor-axis prediction. At a major-axis crossing with nonzero cross-flow the lead keeps the water's speed and direction without calling it slack, and the strip draws no slack mark there. Slack on a rotary station is the full vector at zero, which the cycle may never reach. A rotary station has cross-flow, so its strip draws no threshold lines.

Premium adds the **hodograph** as a second view of the same water, because it is a chart control, not a correction: the readings are already right everywhere, and the default chart gets no worse ([premium](premium.md)). On a rotary station's detail the person switches between the curve and the hodograph. The choice is one preference for every rotary station, stored and synced like the reading preferences in Settings, and it stays stored when Premium lapses while the strip shows. A build without Premium has no switch. The hodograph is the tip of the current vector traced over the cycle on a compass frame, north up:

- The path is the reading. Its shape says how the water turns, and its distance from the origin is speed, on rings at whole units of the reader's speed unit.
- Hour marks sit along the path, labelled with the hour of the cycle.
- The comfort threshold is a circle on the origin in the window blue. The path is blue inside the circle and takes the speed ramp outside it (§6), and go green marks only a true zero vector.
- The selected instant is a vector from the origin to the path, and moving the selection moves it along the path. The commentary stops and magnetic targets are the strip's own instants, shown where they fall on the path: window entry and exit, which are the circle crossings because windows are measured on the full speed, and the strip's maxima, which are major-axis extremes and need not be the path's farthest points. A major-axis crossing is not among them.

The table (§13) stays under both views and is the accessible reading; its direction column is named "Direction". The hourly arrow ring was considered and dropped: it reads at a glance but gives a selected instant nowhere to sit.

---

## 11. Confidence

Bundled harmonic models, downloaded official predictions, and offset-derived timings carry different kinds of uncertainty. Source and fit uncertainty appear in the reading and provenance. Fog marks the last six hours of a confirmed prediction cutoff or a temporary download edge.

**This must not become a badge.** A badge is a label the reader learns to ignore, and it makes confidence a property of the station rather than of the moment being read, which is wrong, because the same station is more certain tomorrow than in six weeks.

The chart itself gets harder to see as confidence drops: **fog**. A translucent wash in the canvas colour lies over the curve, its fill and its marks and thickens as confidence falls, so the drawing sinks into the ground without changing shape or colour. Desaturation, a softening curve and a widening band were considered. Desaturation reads as the past fade, softening reads as a rendering fault, and a band widens with the timing bound but says nothing about a source that is weak for another reason.

Fog alone looks like a broken chart, so **the end of prediction is stated in words**. A source's prediction ends where its data does: an online gate at the last matched sample of a short full-span fetch, after two fresh checks agree on its tail ([scrubber](scrubber.md) §4.2). A Canadian tide preview and an online gate waiting for the next window use the same wash, with download progress or status in the alert row at their temporary edge. Bundled harmonic, subordinate, derived, and CHS-fitted predictions continue without an end in the strip. Elapsed forecast time and a fit's error bound do not add fog. When the selection stops at the confirmed cutoff, the alert line's row under the strip becomes a notice instead of the alert control: an emoji and one sentence saying that Slackwater cannot predict beyond this point ([scrubber](scrubber.md) §12.6). The reader then knows the app is working and the data has run out. Bounded, provisional and final sources stay distinguishable in text (§9, [CHS data model](chs-data-model.md) §4); the fog never carries that distinction alone.

---

## 12. Tide pairing

The model is **current-led, tide-paired**. Current is the hero; a paired tide
track is reference.

- The paired tide must come from a **reference station that is honestly nearby
  and relevant**, carried as a data-layer field, and **named as a different
  place**. Never synthesise a co-located tide curve from the current model. A
  faked co-located curve is convincing precisely because it comes from one model
  — and that is the problem.
- **Fallback: current-only.** Where no honest association exists, drop the tide
  track rather than inventing one, and link out to nearby tide information
  instead.
- A scrubber scrubs **one track**. Sharing a time axis is the point of pairing;
  sharing a scrubber is what made both tracks crowded.

---

## 13. The table, and accessibility

**Every chart has a table behind it.** The events table is the trust anchor and
the primary accessibility path: plain rows of slack, max flood and max ebb with
times and speeds. It is where absolute clock times belong (§5.5), and it is what
a reader falls back to when they do not trust the drawing.

- Every chart carries a spoken description: the station, what the next event is,
  and its **dated** time. A bare `hh:mm` leaves a reader unable to tell which
  day.
- The description must be true on **every rendering path**. "Computed from
  harmonic constituents" is true everywhere; "computed on this device" is false
  the moment the same markup is prerendered.
- **A prerendered chart must not make claims about the present.** A countdown
  against a build-time clock is a reading that is days old and drifting, in the
  one place a reader without scripting sees it. Relative time requires a live
  clock; without one, state the absolute time.
- Times and speeds use tabular figures, so a scanned column does not jitter.
- The shareable unit is **the window**, not "the tide" — a transit opportunity is
  the thing a crew puts in a calendar.

---

## 14. Executable invariants

The rules above that can be tested should be, because most of them have already
regressed once. Minimum set:

- Two series with different peak speeds produce **different fill colours at their
  peaks**. This is the assertion that fails if auto-fitting is ever reintroduced
  into colour (§6.2).
- **No ramp stop is green-dominant** (§6.3).
- **Ramp luminance is monotonic** across sampled positions (§6.3).
- Label ink on the fill clears its contrast floor **at the ramp's worst point**,
  not at a convenient one (§6.6).
- The go colour and the window's blue resolve from the **shared window
  predicate** on every surface that shows them (§6.1).
- A schematic series yields **no windows and no speed marks** (§9).
- The maximum-time row draws **exactly when the station's reading is reach and it has maxima**, decided from the station's model and unchanged by which span is loaded or which date is picked (§1, §5.4.1). Not yet tested; the shipped row has no reach reading to check (§16).
- **Source-text tripwires** for retired colour literals and for direction colours
  inside the current-drawing path. These catch the actual failure mode — a
  literal creeping back in — which a rendered-colour test does not.

---

## 15. Low-resolution surfaces: the list card and the widget

A card in the list and a medium widget are the same drawing at about a
sixth of the detail's width, with no scrubber and no axis. They keep the
thesis of §1 — *can I go, and when* without reading a speed — and drop
every mark that only earns its place at scale. The card and the widget are
**identical**: the widget is the card, rendered on the home screen.

### 15.1 What the curve shows

- **One and a half swings back, two and a half ahead.** Half the M2 period per swing (≈6.2 h),
  four swings in all; the past faded, the forecast at full strength, a white dot at now.
- **The window is the only window mark.** The run is drawn on the line in
  blue, with the slack inside it in the go colour and the line outside every
  window in the ramp's yellow floor (§5.2), from
  the SHARED window predicate (§6.1). The threshold lines draw as on the detail
  (scrubber §12.3), at the same stations: the dotted pair in the zero line's ink, in place of the zero line, and
  inside the card's fit, so the card and the page it opens into mark the reader's limit the same way.
- **No dots on a measured current.** The window is marked by the run on the line and the
  slack by its short green stroke (#821); the window's edges get no dots. Only a derived gate's
  slacks draw as dots.
- **Peaks are context at every station** (§5.4). The card has no room for
  peak times, so it keeps the narrows order even where the detail leads with
  the peaks (§5.1): the speed, no unit, and the direction arrow hang
  off the peak, below a velocity crest and above a trough, following the curve's approach with flood/ebb sign as the flat-approach fallback. A reading that would
  leave the plot that way (its value reaches about 38 pt from the peak)
  hangs off the other side instead, so it never lands on the card's name
  rows or its axis times. Values near the curve never carry a unit — the
  reading in the top-right corner states the unit once.
- **Absolute times have one home** (§5.5): a single row under the curve,
  one time per drawn window at its opening, or each exact slack for a continuous window spanning several slacks, and one per slack mark outside every drawn window (§5.3). These axis times use go green. Peak times are not
  shown; they are in the schedule behind the detail. The row keeps 24 pt
  clear of each canvas edge, and in time order drops a time less than
  48 pt after the last one kept, so two marks close together print one
  time rather than two over each other.
- **Colour is state** (§6): yellow outside the window, blue for the window, the go colour
  for slack, and
  nothing coloured by direction on the line or the marks. The card's fill is
  the detail's: blue beneath the curve in each flood lobe, fading to clear at
  zero, and none in an ebb lobe, where the curve-to-zero area would sit above
  the curve. The yellow is the line's and never the area's, so beside tide cards a current
  card reads as blue water with a yellow line: the line, not the card, says the water is over
  the reader's limit. Filling the area in the line's yellow turns the whole card yellow.

### 15.2 The reading

The top-right reading is the surface's readout: the speed with its unit,
and under it the direction — the phase word, the direction (cardinal or bearing) and the bearing arrow
by the sign of the velocity. Within one second of the predicted zero
instant, the word is *Slack* in the go colour,
as on the detail lead, and the direction still shows. Elsewhere in a window the
word is the phase; under 0.05 kn the direction gives way to a
neutral mark of the same footprint so the header never changes size. No
pill: a pill states a phase without a speed or a direction, which is two of the
three things the reader came for.

### 15.3 Counting down

A surface that is refreshed on a clock — the widget — counts, but only
once the answer is worth glancing at. Under two hours before a window's
closing, a chip floats over the card's faded past swing: "SLACK WINDOW
ENDS" in the window's blue over a live timer to the closing, minutes and seconds, because inside
that stretch the question has changed to *how long do I have* (§5.4.1).
Beyond two hours the corner shows nothing — there is no "> 2 hrs" state —
and the reading alone, unchanged, says the phase or Slack. The list card, which the
reader is looking at rather than glancing at, never counts down; the
countdown is one tap away in the detail readout.

### 15.4 Tides on the same surface

A tide card draws its turns with a dot, the height (no unit) and a to-bar
arrow hanging off the turn toward the plot middle, and each turn's time on
the bottom row. It follows the geometry of §15.1, not its thesis: on a tide
the turns *are* the events (§1). A low near the top of the plot or a high
near its bottom hangs its reading off the other side of the dot, and the
turn times are thinned by the same edge and spacing rule as a current's.
A turn's dot, arrow and time share one ink, high teal or low amber (list
§6.4), where a current's slack times use go green.

### 15.5 The small widget

The small widget is the same card one row shorter: the name, then the
reading with its direction on one line — height and a rising/falling arrow,
or speed and the direction arrow with its cardinal or bearing, *Slack* in the go colour
where the reading says it (§15.2) — and the curve below. The curve is the medium card's own
points over a narrower span: half a swing behind now and one and a half
ahead, so now sits a quarter in and the next turn or window lands mid-card
with its own value and time. No phase word and no caption line: the arrow's
colour is the phase, and the curve's labels are the schedule. Turns near
either edge keep their dot and time and drop the value, as on the card. A
derived gate, which has no curve, keeps a *Slack · time* line.

### 15.6 Lock-screen widgets

The circular and rectangular lock-screen widgets draw `StationCardGraph`,
with its now dot, dimmed past, slack-window strokes and, where it draws, threshold pair (§15.1). The circular
widget shows three hours on either side of now above the next-event time,
without curve labels. The rectangle shows the place and current height or speed
above the small widget's curve span, keeping axis times but omitting
hanging readings. Derived gates use their schematic phase curve, without
speed values or measured slack windows. The inline family keeps its text
layout because it cannot contain a chart.
The rectangle reserves a 22-point time-label lane below the curve so low
tide dots and strokes cannot intersect the times.

All three declare a removable transparent widget container, including
their locked and empty states.
The locked state uses the watch's tide icon; tapping it opens the Premium
support explanation in Settings. Loading placeholders use the same icon,
without calculating predictions or linking subscribers to Premium.

## 16. Implementation status

This spec is the target. The iOS app at the time of writing has not reached these parts of it;
scrubber §18 holds the detail strip's own list. Fixing one should remove it here.

- **Reach and narrows are not classed** (§1, §5.4.1, §14). No code reads a station's yearly
  peak or compares it with the make-way anchor. The maximum-time row draws at every measured
  current with maxima, online gates included (`TimelineGeo.hasPeakTimes`), and the §14
  invariant on it has no test.
- **The ramp's floor is a constant, not the reader's threshold** (§3, §6.3 rule 4).
  `currentSpeedRampAnchorsKn` is `[0.5, 3, 8, 12]`; the threshold moves the window and the
  threshold lines, not the ramp. The floor is flat yellow to 3 kn, so this does not show, but "one number" is not yet
  true of the fill.
- **The threshold is printed nowhere on the detail** (§3): there is no `for 41m @ 0.5 kn`, and
  the unbounded-window wording of §4.1 (*under 0.5 kn all day*) is target wording. The shipped
  commentary stops are Slack, Slack window, Slack window closes, Max flood and Max ebb (scrubber
  §10), which §4.2 keeps.
- **No hodograph** (§10). A rotary station has only the major-axis strip, and the detail offers
  no view switch. The bundle carries slackwater-database's class as `rotary` and
  `CurrentStationRecord.isRotary` reads it, but no view uses it until the hodograph is drawn (#971).
- **"Set" still reaches people** (§10, detail §8.6 and §10.1, list §6.2). The printed current
  table's column, the Station details rows and provenance footers, and the spoken card reading
  still say set; the documents say direction.
- **Slack is an instant.** `slackCoreThresholdKn` is 0 and the kit returns no duration at a
  zero threshold. The go colour uses the one-second reading rule and a fixed-width stroke for
  each zero instant (`SlackWindow.swift`), as scrubber §13.2 describes. The maximum-detail sheet
  does not report a slack-duration comparison because an instant has no measured duration.
