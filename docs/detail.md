# Slackwater station detail — living product specification

Status: normative, living document

This document defines the station detail page as a product and interaction contract: everything a person sees after opening a station, apart from the scrubber itself. It is the source of truth for reimplementing the detail on iOS, Android, and the web.

The current iOS implementation is the reference implementation. Exact iOS values are recorded as reference tokens. Requirements use **must**, recommendations use **should**, and iOS implementation details are labelled as such. One logical unit is one iOS point, one Android dp, or one CSS pixel.

[`scrubber.md`](scrubber.md) owns the scrubber: the lead reading, commentary and Now pills, the moving strip, and the sky. [`list.md`](list.md) owns how a person reaches a detail. [`alerts.md`](alerts.md) owns alert rules. [`current-charts.md`](current-charts.md) owns current semantics. Where this document mentions those, it covers only the handoff.

## 1. Scope

This document covers:

1. which page each station kind opens, and the order of its sections;
2. the header: back, share, favorite, title, and the map handoff;
3. the summary tiles and their sheets;
4. related-station links;
5. the multi-day schedule, its day disclosure, and its row highlight;
6. the week-range bar and date picker;
7. the footer: provenance, station details, and problem reports;
8. the Nearby section;
9. waiting and unavailable pages, additional-download notices, and online honesty cards; and
10. sharing a moment.

## 2. Product idea

A detail page answers one question for one station: what is the water doing now, and when does it next change? The scrubber answers it for any instant. Everything else on the page either supports that answer (the schedule, the tiles) or says how far to trust it (the provenance and the honesty cards).

Three rules hold across every kind:

- **The scrubber is the page's clock.** The schedule highlight, the Next max and Range tiles, the share link, and the alert offer all describe the scrubber's selected instant. Tapping a schedule row or a Moon fact moves the scrubber; it never opens a second time readout.
- **Honest about origin.** Every page says where its numbers come from and that they are not for navigation. A page with no usable prediction says so instead of drawing a curve.
- **Station-local time.** All dates and clocks use the station's time zone (scrubber §4.1).

## 3. Kinds and pages

| Station | Page | Before data is ready |
|---|---|---|
| NOAA or TICON tide | Tide detail | — |
| NOAA current | Current detail | — |
| Canadian tide port | Tide detail, including a finite downloaded preview | Waiting page (§12.1) |
| Canadian fitted current gate | Current detail, with an additional-download notice (§12.2) | Waiting page |
| Canadian online current gate | Online detail | Online honesty card (§12.3) |
| Canadian derived gate | Derived-gate detail | Waiting page for its reference port |
| Station with no predictions | Unavailable page (§13) | — |

Opening a Canadian station that needs a download moves its download to the front of the queue and clears an earlier failure. The page must replace itself with the real detail as soon as the data arrives, without the person navigating again. A refined model or a changed slack threshold rebuilds the open page while keeping the selected instant (scrubber §17, scenario 38).

Opening any page in this table except the unavailable page records the station in Recents (list §5.6).

## 4. Page composition

Detail pages scroll vertically, with the system navigation bar hidden; the header (§5) supplies its own Back. An edge swipe also goes back.

Folding or unfolding an iPhone Duo keeps the chosen schedule week. If the schedule reaches the upper half of the viewport, the rebuilt page scrolls to the schedule after its data loads. A glimpse of the schedule below the chart leaves the chart in view. Scrolling or choosing another date cancels a pending restoration. The exact vertical offset within the schedule is not preserved across the two layouts; positions below the schedule return to the chart.

Sections, top to bottom:

| # | Section | Tide | Current | Derived gate | Online gate |
|---|---|---|---|---|---|
| 1 | Header | ✓ | ✓ | ✓ | ✓ |
| 2 | Scrubber card | ✓ | ✓ | ✓ | when a window is downloaded |
| 3 | Download notice | while a preview is showing | while an early model is showing | | while an edge re-anchor's block downloads (§12.3) |
| 4 | Summary tiles | Range, Moon | Next max, Moon | Shape only, Moon | Next max, Moon |
| 5 | Station links (§7) | Nearby current | Tide at port, or nearby tide | Tide at port | Tide at port, or nearby tide |
| 6 | Schedule card | ✓ | ✓ | ✓ | when a window is downloaded |
| 7 | Footer | ✓ | ✓ | ✓ | ✓ |
| 8 | Station details | ✓ | ✓ | ✓ | ✓ |
| 9 | Nearby | ✓ | ✓ | ✓ | ✓ |

The alert row's slot shows the end-of-prediction notice at a confirmed online cutoff. At a Canadian tide preview's last sample or the forward edge waiting on an online download, the row shows download progress or status. Swiping away restores the usual row for that station. See [scrubber §12.6](scrubber.md#126-confidence-fog-and-the-end-of-prediction).

The derived gate adds its large-tide note, when it has one, beneath its tiles. The online gate adds "Large-tide context: <note>. This is not a prediction for this pass." above its footer when it has one.

An online gate with no scrubber shows the week-range bar alone, but only when some downloaded window exists; a gate that has never downloaded shows no bar.

Reference spacing: links 12 units below the scrubber card, the schedule 14 below the links, the footer 14 below the schedule, Nearby 28 below the footer, and 42 at the end. Cards are inset 16 units, filled white at 5% with a 0.5-unit stroke in go green at 16%, and rounded to 24 units.

The scrubber card is the exception. Despite its name it has no fill, stroke, or rounding, and it is not inset: the strip runs to both edges of the viewport, and the page is its frame. The alert line and station links beneath it keep the 16-unit inset. The page also scrolls under the status bar, so the strip's sky ([scrubber §1](scrubber.md#1-scope)) starts at the top of the screen, behind the header, and spans the same full width. Where a device has a safe-area inset on a side edge, the header and cards stay inside it, and the strip and sky run on under it.

## 5. Header

```text
 (‹)                                   (⇪) (☆)
                  Station name
             Region • 1.2 nm
```

**Chrome row.** Three 44-unit circular glass buttons: Back on the left; Share and the favorite star on the right, Share inboard of the star. They stay 44 units at every text size.

- **Back** ("Back") returns to the previous page.
- **Share** ("Share") shares the station's public link (§15). It is absent when the station has no published link.
- **Favorite** ("Add favorite" / "Remove favorite") toggles the station in Favorites. The filled star is sun gold (`#F0C860`). It appears on every page except the unavailable page, including the waiting page and online gates.

**Title.** The station name, centred. Beneath it the region, then " • " and the distance in nautical miles when location is authorized with a fix (list §5.1 formatting). There is no station-kind label.

Tapping the title returns to the map, focused on this station at street-level zoom (12.5 on iOS). The title is a button only when the station is on the map.

## 6. Summary tiles

Two tiles sit side by side beneath the scrubber. Each has a small uppercase label, a large value, and a caption. A tile with a sheet shows a chevron beside its label and is a button; a tile without one is inert.

All tiles describe the scrubber's selected instant and update as it moves.

### 6.1 Range (tide)

- **Value:** the height difference between the extreme behind the selection and the one ahead of it, with its unit.
- **Caption:** "low to high" or "high to low".
- **Absent** when either neighbouring extreme is missing.

The tile ranks the quantity it prints. Its mark is about this **swing**, never about the height of either turn beside it: a station can have a big range on a day whose low is unremarkable, so the two are different judgements and only the first belongs here. The level question has its own section of the sheet (§6.4).

The swing is ranked against every swing in the fifteen calendar days either side of the selection, in the station's own time zone. That window needs no annual constituent — the semidiurnal and diurnal terms and the fortnightly and perigean beats between them all resolve inside a 60-day CHS fit — so the mark works at every station.

A swing in the top tenth of that window marks. The threshold is the feature: a fortnight holds about 29 highs, so the top tenth is roughly one spring series, and a mark that fires more often than that says nothing.

The caption has one line and three claimants, in this order:

1. **Seasonal.** At a seasonally dominated station (§6.4) it reads "mostly seasonal" when the seasonal ratio is 3 or more and "partly seasonal" otherwise. This outranks the rest: a reader who does not know the number is barely a tide will misread a claim that it is large.
2. **The standing.** "the fortnight's biggest" when no swing in the window goes further, otherwise "beyond normal here".
3. **The direction**, which the curve and the schedule both already show.

The glyph follows the same order: a calendar at a seasonal station, otherwise a vertical span glyph on a marked tile and none on an unmarked one. The mark is also spoken, never carried by glyph or colour alone.

The tile opens the Range sheet wherever there is something behind the number — a fortnight to rank the swing against, or water that follows a year. A station with neither keeps an inert tile.

### 6.2 Next max (current and online gate)

- **Value:** the speed of the next maximum after the selection, skipping same-direction minima, with "~" in front and attention amber ink while the model is provisional.
- **Caption:** "Flood at <time>" or "Ebb at <time>".
- **Absent** when no maximum follows.

At a harmonic current station the tile ranks that maximum against the fifteen calendar days either side, **within its own direction**: floods against floods and ebbs against ebbs. Most gates are not symmetric, so one combined ranking would mean the weaker direction never marked at all, however remarkable a maximum is for that direction — and a reader waiting on the flood is not helped by being told the ebbs are bigger.

A maximum in the top tenth of its direction's window marks, on the same threshold the Range tile uses. The caption keeps its time in every state, because the time is the half a reader acts on: the direction word carries the standing instead, reading "Hardest flood · <time>" where nothing in the window runs harder, "Strong flood · <time>" where it merely marks, and "Flood at <time>" otherwise. A marked tile gains the vertical span glyph and opens the Next max sheet (§6.5).

**Inert on an online gate and on a derived gate**, and that is the data rather than a choice: an online gate's detail is bounded by `Timeline.window(anchor:)` — 228 elapsed hours, about nine and a half days — where a fortnight either side needs thirty, and a derived gate has no speed at all.

#### Offline Deception Pass comparison

Deception Pass opens with one NOAA prediction. In development and TestFlight builds with `STILLWELL_COMPARISON`, Premium readers can tap the glass chevron beside the speed to compare predictions when the NOAA reference matches PUG1701 bin 33 and all three bundled file hashes match. Free readers see the normal detail. Use the existing Premium entitlement, including an active free day. Keep the date and cursor when expanding or collapsing. A new catalogue link, alert or loss of Premium restores the ordinary view. Never persist comparison mode.

NOAA remains the source for the main reading, events, peak rankings and schedule. The centred NOAA speed stays in place. Stillwell 23 opens on the left and Stillwell 25 on the right. At larger text sizes the fits move below NOAA and stack at accessibility sizes. All three readings show full vector speeds in the selected unit at the same instant. Below them, compare the nearest NOAA minimum within six hours with each fit’s nearest minimum within 90 minutes of it. Signed offsets are elapsed minutes relative to NOAA. A dash indicates no match. The information sheet shows the exact local dates, speeds in knots, bearings and the two separate held-out checks. Agreement between these fits does not establish accuracy. Both use the same observations.

The information button opens the comparison sheet. End that sheet with the experimental warning, observation period, depth, hidden-window explanation and limitations. Hide slack windows, alert creation, sharing, station feedback, calendar and printing. Label the next NOAA peak as an along-channel peak. The current can continue flowing at minimum speed. Suppress direction at or below 0.5 kn. The two-day results describe shorter refits from the same deployment and give no assurance of a safe crossing.

### 6.3 Shape only (derived gate)

Inert. Label "Shape only", value "No speed", caption "<port> tides". It states plainly that this gate has timing and no speed.

### 6.4 Range sheet

Title "Range", with Done. It opens with the value and "The difference between this swing's high and low, <direction>."

Beneath that it answers three questions, each in its own titled section with its own figure. They are different quantities on different axes — a swing, a level, and a calendar — and one figure for all three reads as a conflation. A section is absent, never empty, when its question cannot be answered at this station.

**"Is this beyond normal?"** One bar per whole station-local day across the fortnight, each carrying that day's biggest swing, on one scale so the biggest day fills the box. The selected day is marked and the next bigger day is flagged ahead of it. Days are the unit rather than swings because rises and falls alternate large and small four times a day, which swamps the fortnightly beat that answers the question; the series is labelled "Each bar is one day's biggest swing" because the caption beneath counts swings, and at a mixed station the marked day's biggest is often not the selected one. The window runs local midnight to local midnight, so anything after its last midnight is a fragment and is dropped. A finger held briefly on the bars (a quarter second, shorter than the timeline's half-second press so it feels immediate when meant, long enough that an unhurried scroll's first pause is not taken for it) lights the bar under it and prints its day and size above it ("Oct 6 · 10.6 ft"); sliding moves the light bar to bar with a tick at each change, and lifting moves the timeline to that day's swing — the swing whose size was just shown, not the day's midnight — and closes the sheet. Lifting always goes — the timeline is one swipe back — with one exception: a finger that moved up or down the sheet further than it moved along the bars (and more than 20 pt) was scrolling, so the light goes out and lifting does nothing, because the figure sits at the top of a sheet that scrolls and a scroll must not close it and move the timeline under the reader. The hold is what gives the sheet its scroll: a finger that moves before it completes fails the press and the scroll view takes the touch. A plain drag gesture, attached alone or as a simultaneous one, kept the touch, and a swipe that began on the bars either did nothing or closed the sheet and jumped (a UI test flicks up from the bars and expects the sheet to stay open and the timeline to stay put; whether the sheet then scrolls cannot be seen in the simulator, whose synthetic flick does not move this sheet, so scroll-through is checked on a device). A touch the system takes away leaves no bar lit. VoiceOver has the same reach without the slide: the figure is adjustable, swiping up or down steps a day at a time from the selected one and reads its day and size, and a double-tap goes there. Beneath the bars, the Moon's new, quarter and full phases are drawn under the days they fall on, in the calendar convention (filled for full, empty for new, half-lit with the lit side right while waxing), because the beat the bars show *is* the spring/neap cycle and seeing the phases under it says so without a sentence, as NOAA's own tide plots do. A phase on the dropped fragment day is not drawn. The series caption reads "Each bar is one day's biggest swing. Springs follow the new and full moon." where the bars bear that out — the days nearer a new or full moon average at least 5% bigger than the days nearer a quarter — and plain "Each bar is one day's biggest swing." where they do not, because at a diurnal station the fortnightly beat follows the Moon's declination and the phases drift across it. VoiceOver names each phase with its day. The caption beneath reads "The biggest swing of the fortnight." or "Bigger than all but N of this fortnight's M swings.", the latter tapping through to the next bigger swing.

**"Against this station's own ends"** is a section drawing rather than a chart. On one vertical scale: the station's HAT and LAT, the fortnight's highest high and lowest low, and the selected turn. Each line carries its own height; extension lines run back to a chain of differences, with an outer chain for the station's whole range. The caption's number is one of those drawn dimensions rather than a separate calculation beside them. Two levels closer on screen than the minimum separation draw as one line keeping the surviving level's name, because the shared scale is the premise and nudging either apart would break it. The whole section is absent where the station has no astronomical bounds.

**"When this station runs biggest"** is twelve whole calendar months around the selection, drawn as the envelope the monthly highest high and lowest low trace, with the solstices and equinoxes ruled at their dates inside their months and the reader's own month ruled solid. Whole months because a window cut mid-month leaves a shallower half-month at each end, which draws as a season that is really an artefact of the cut. The Moon's fortnightly cycle averages out across a year; what shapes this envelope is the Sun's declination, so the turning points of the year are the marks worth reading the peaks against, and the Moon is deliberately absent here. Captioned "Widest around <month>, near the solstice." where the two widest months sit nearer the solstices than the equinoxes (summed distances from each month's midpoint to its nearest of each kind, decided only when the two sums differ by more than 50 days, and only when each of the two months itself sits nearer the winning kind — August and December sum to the solstices, but August is nearer the September equinox, so that pair makes no claim whichever is wider), "…, near the equinox." for the other pair, and plain "Widest around <month>." for a station between kinds — May/November (71 days against 112) or February/August (69 against 114, only 44.65 apart at Friday Harbor in 2026, which is why the band is 50 and not 45) — which makes no claim; April/October, under four weeks from the equinoxes against nine from the solstices (51 against 132), decides. The seasons are searched six months past the window so an edge month is scored against its true nearest rather than the one that happens to be inside. The station's tide type is never stored or inferred from the source; the data decides.

This section is **not** gated on the station's astronomical bounds, unlike the one above it. The rule that a yearly claim needs a non-zero `SA` or `SSA` governs claims about *level* — the gap to a datum, "the lowest low of the year" — because those depend on where the season puts mean water level. This claim is about *range*. Sa and Ssa move mean level, and within a month that offset lifts the month's highest high and its lowest low together, so it cancels out of the span; what widens the range across a year is the solar and declinational structure, which every constituent set carries. Measured across the bundle, Chignik has no bounds and varies 1.24× across the year while Portland has them and varies 1.16×.

At a seasonally dominated station the sheet then adds a "Yearly change" row: "about the same as the daily tide" when the ratio rounds to 1, "about N× the daily tide", rounded to tens from 10 and to tenths below, or "far larger than the daily tide, which is too small to measure" when the ratio is infinite.

The seasonal ratio is the one the database sets `seasonal_dominant` on: the peak of the seasonal curve Sa·cos(θ − g_Sa) + Ssa·cos(2θ − g_Ssa) over a year, sampled every half degree, divided by the principal tide M2+S2+K1+O1. Sa and Ssa are read under every name the sources use (SA, Sa, SSA, Ssa, and Kartverket's SA_KV with its phase moved by 283.4°). A principal tide of zero makes the ratio infinite. It is taken from the reference station's model for a subordinate. It exists only for stations the database flags as seasonally dominated. [The yearly tidal claims rule](../CONTRIBUTING.md#yearly-tidal-claims) applies: never infer it from the data source.

The explanation depends on the ratio:

- **3 or more:** "The water at <place> rises and falls far more across a year than it does across a day. Rivers, lakes and lagoons behave this way: the level follows the seasons — runoff, rainfall, wind — and the daily tide is a ripple on top of it." and "The highs and lows below are still computed the same way and are still correct. They are just a small movement inside a much larger seasonal one, so a whole day can sit above or below what the same day looks like six months from now."
- **Below 3:** "The water at <place> has a real tide, and a yearly cycle of about the same size. The times below are unaffected — high and low arrive when they arrive — but the heights drift across the year as the seasonal level rises and falls underneath them."

### 6.5 Next max sheet

Title "Next max", with Done. It opens with the speed and "The hardest the water runs before it turns, at <place>." Then two sections, each with its own figure.

**"Is this beyond normal?"** One bar per whole station-local day across the fortnight, each carrying that day's hardest maximum *in the selected direction*, on one scale. The selected day is marked and the next harder day flagged ahead of it. The bars slide and the Moon's phases are drawn under them exactly as on the Range sheet (§6.4), because a maximum's speed beats with the Moon the way a swing does; the lit bar's label prints the speed in the reader's unit. Labelled "Each bar is one day's hardest flood." or "…hardest ebb.", with "Springs follow the new and full moon." appended on the same evidence rule as the Range sheet. Captioned "The hardest flood of the fortnight." or "Harder than all but N of this fortnight's M.", the latter tapping through to that maximum.

Slack is a zero-current instant, so the sheet does not describe slack as having a duration. The comfort-current window is a separate interval.

**"When this gate runs hardest"** is twelve whole calendar months, drawn as the envelope that direction's monthly maxima trace — its strongest and its weakest — with the solstices and equinoxes ruled and the reader's own month ruled solid, as on the Range sheet. Captioned "Hardest around <month>.", with ", near the solstice" or ", near the equinox" appended on the same rule the Range sheet uses.

Per direction rather than flood-to-ebb: a band drawn from the hardest ebb to the hardest flood is centred on zero, which makes a tenth's seasonal variation a twentieth of the drawn height and the year reads as a flat ribbon. One direction's own spread is the question the sheet is asking anyway.

There is deliberately **no section measured against the station's own ends**, as the Range sheet has. LAT and HAT are hydrographic datums for water *level*; no equivalent astronomical floor and ceiling is published for current *speed*, and `CurrentStationRecord` carries no datum fields at all. Nothing to measure against is not the same as a value we happen to lack.

### 6.6 Moon (every kind)

- **Glyph:** the Moon's lit shape, or the eclipse, at the selected instant and place. The bright limb uses Almanac's observer orientation, matching the Moon sheet instead of an upright calendar-phase convention. The sky backdrop uses the same observer orientation (scrubber §14).
- **Value:** an eclipse in progress ("Solar Eclipse", "Total Eclipse", "Partial Eclipse", "Penumbral Eclipse"), otherwise the phase: "New Moon", "Waxing Crescent", "First Quarter", "Waxing Gibbous", "Full Moon", "Waning Gibbous", "Last Quarter", "Waning Crescent". New and full span 1.7 days either side; the quarters span 1.4.
- **Caption:** the tide the Moon is driving: "Perigean spring tide", "Apogean spring tide", "Perigean neap tide", "Apogean neap tide", "Perigean tide", "Apogean tide", "Spring tide", or "Neap tide". Perigee and apogee count within 2 days. When none applies, "<N>% lit".
- **Absent** outside the years the astronomy library supports (1950–2101 today).

The tile opens the Moon sheet.

### 6.7 Moon sheet

Title "Moon", with Done. From top to bottom:

1. the glyph, tilted as the Moon stands in the station's sky at the selected instant (bright limb from the zenith, as an observer facing the Moon sees it; the eclipse shadow does not turn with it), the phase or eclipse name, "<N>% lit", a sentence about the phase, and the tide label with its explanation;
2. "Distance from Earth" in kilometres rounded to 100, with a schematic orbit marking "Closest" and "Farthest" dates;
3. moonrise and moonset times, or "—";
4. the next full and next new Moon;
5. the last visible lunar and solar eclipses, or "None visible from here."; and
6. upcoming eclipses: the next of each lunar kind within five years in date order ("Next lunar eclipse", then "Then"), and the next solar eclipse.

Every row with a time is a button. Activating it closes the sheet and moves the scrubber to that time: an eclipse goes to its first contact, and a full or new Moon goes to the night the Moon stands highest between nautical dusk and dawn. Dates show the year only when it differs from the selected instant's year.

## 7. Station links

A row of small go-green links with a branch icon, each at least 44 units tall. They sit side by side, aligned to the trailing edge, and stack vertically at accessibility text sizes. Following one pushes a page, so Back returns here.

| Link | Shown on | Copy |
|---|---|---|
| Tide at port | Current, online gate, derived gate | "Tide at <port>" |
| Nearby station | Tide (nearest current); current and online gate (nearest tide when no port is paired) | "Currents at <name> · <distance>" or "Tide at <name> · <distance>" |
| Other locations | Every page with a link row, when same-named stations of the same series exist | "Other locations (N)" |

A nearby-station link appears only within 20 km. A current's paired tide port comes from the data, not from distance. A derived gate always links its own reference port.

"Other locations" opens the namesake chooser. A choice there replaces this station in the list's Near Me and search (list §5.3).

## 8. Schedule

The schedule card lists the station's events for seven calendar days, grouped by day. It heads with the week-range bar (§9) and ends with the Print Table and Add to Calendar row (§8.6).

### 8.1 Span

The schedule starts at the anchor, the station-local midnight of the schedule week, and runs seven calendar days built with the station's calendar. A daylight-saving week still has seven days. The anchor and the window are defined in scrubber §4.1 and §4.2; the schedule must not derive its own.

The anchor is today's midnight when a page opens. It moves:

- to a picked day (§9);
- to the selected day after the scrubber has rested for 600 ms outside the current window, on tide, current, and derived-gate pages (scrubber §4.2); the online gate follows by `Timeline.edgeReanchor` instead — a rest of 600 ms within half a viewport plus one hour of either window end moves the anchor to that day, at once when a stored block covers it and after the download otherwise; and
- back to today when Now is activated.

### 8.2 Events

| Kind | Rows |
|---|---|
| Tide | Highs and lows, each with its height |
| Current | Slacks with no value; maximum flood and ebb with speed and direction |
| Online gate | As current |
| Derived gate | Slacks only, with no value |

Every kind also lists lunar and solar eclipses visible from the station, timed at first contact, with the time of greatest eclipse as the value.

### 8.3 Days

Each day with at least one event gets a header. A day with no events gets none.

- **Left:** "Today", "Tomorrow", or "Yesterday" relative to the station-local day of the scrubber session's `now` (scrubber §4.1), not the device clock, otherwise the short weekday, with a localized short date beneath.
- **Right, when collapsed:** sunrise and sunset stacked beside the disclosure chevron, both in sunrise ink (`#F0D890`); their symbols tell them apart. They share the day/date header height.
- **When expanded:** the water events appear directly below the day header. Sun activity is available in the persistent Sun card beside Moon, below the water summary.

Only one day is open at a time. The anchor day starts open. Tapping an open day closes it; tapping another day opens it and closes the first.

#### Sun card

The full-width water summary sits above a paired row of equal Moon and Sun cards. When the detail pane is at least 700 points wide, all three share one row: the water summary takes half the available card width, with Moon and Sun sharing the rest. On a tide detail, Range includes a week of seven station-local calendar days: one small bar per day's biggest swing, with a height scale shared across the week. The bars fill the open right side beside the Range readout, keeping the card at its original compact height. Each bar carries its station-local weekday in the locale’s narrow format (for example, M for Monday in English), following the displayed week’s start day. The white letters sit on a darkened band at the bottom on a shared baseline. Up to 20 points of height contain the label; the remaining height scales with the daily swing, preserving differences between small ranges. Days without a complete peak keep an empty, unlabeled slot. At accessibility text sizes, the bars stack below the readout to preserve room for the text. The scrubber's day is highlighted. The week holds while the scrubber moves through its first five days, so the bars stand still and only the highlight moves. Reaching the sixth day, which leaves one day of outlook, starts a new week on that day; moving back before the first day starts a week whose fifth day is the scrubber's, so either direction travels five days between new weeks. The page opens on a week starting the day it opens on, Now returns to a week starting today, and picking a date starts the week on that date; the bars ignore the scrubber's ride to those places until it rests. Only complete days from the loaded timeline draw a bar, and a day not yet loaded keeps its empty slot; the comparison follows timeline jumps and does not start another prediction request. The full comparison remains available in the Range sheet.

The Sun card matches Moon's size. At accessibility text sizes, Moon and Sun stack vertically. Its primary readout names and times the next sunrise or sunset relative to the selected instant, with total daylight in hours and minutes underneath. Missing values display “—”. A disclosure chevron and a tap anywhere on the card open Sun activity.

#### Sun activity sheet

The sheet uses the selected place’s coordinates and local calendar day, including 23- and 25-hour days. Events run chronologically from astronomical, nautical, and civil dawn through sunrise, solar noon, sunset, and the three dusk stages. Native symbols accompany explicit event labels. Each event row carries an `info.circle` button, its own tap target so it never jumps the timeline, that opens a 280-unit popover (scaled with text size) explaining that moment. Missing events appear last with “—”. At accessibility text sizes, each time moves below its label.

Previous event and Next event links in the popup jump the timeline to the nearest sunrise or sunset strictly before or after the selected instant and close the popup. Their event names, day labels, and times identify the destination across midnight. Solar noon and twilight events are available through the sheet. A direction with no sunrise or sunset in the loaded timeline has no link, including during polar day or night; navigation uses only the loaded timeline.

Between the previous/next event cards and the event table, “Distance from Earth” shows the Sun's distance in kilometres rounded to 10,000, with a schematic view of Earth orbiting the Sun. Almanac supplies the current distance and nearest perihelion and aphelion, including their dates and distances. Each endpoint jumps the timeline and dismisses the sheet. The diagram exaggerates eccentricity to make the Sun’s offset visible, with a caption explaining the schematic scale. All printed values use Almanac’s actual results. Orbit facts and the day's event calculations run off the main actor.

The golden and blue hours sit among those events in time order, one row per edge. Golden hour is the Sun's center between the horizon and +6°: the morning row “Golden hour ends” (+6° rising) follows Sunrise, and the evening row “Golden hour begins” (+6° falling) precedes Sunset. Blue hour is the Sun's center between −4° and −8°: “Blue hour begins” and “Blue hour ends” at −8° then −4° rising in the morning, and at −4° then −8° falling in the evening. A golden- or blue-hour edge the day does not reach, as at high latitude, has no row. `sunWindowEdges` (`SunWindows.swift`) supplies these edges, and `sunWindowSpans` pairs the same edges into spans.

On today's date at the station, a thin mint line shows the current local time. It follows events in the same minute and precedes later events and rows without times. Events within ten minutes on either side appear in bold, counting the displayed minutes and including both endpoints. The marker and relative day labels refresh each minute. The marker has no tap action.

Every event row with a time is a button: tapping it moves the timeline to that time and closes the sheet.

Daylight duration totals the elapsed time above the horizon between that day’s rise/set crossings at the bottom of the table; it displays “—” when either crossing is absent. Almanac supplies sea-level times for an unobstructed horizon. Calculations run off the main actor; failures show an unavailable message rather than missing-event dashes.

### 8.4 Rows

```text
 6:42 AM                     6.2 ft     [ ↑ HIGH ]
```

- **Time:** station-local clock, monospaced, at least 58 units wide.
- **Value:** the height or speed, or "—" when there is none.
- **Pill:** a trailing column at least 120 units wide. Long labels wrap at larger text sizes.

| Pill | Glyph and word | Ink on fill |
|---|---|---|
| High | ↑ HIGH | Navy on high teal `#2DD4BF` |
| Low | ↓ LOW | Navy on low amber `#FBBF24` |
| Flood | Direction arrow, direction (compass point or bearing), FLOOD | Navy on flood `#4A9FD8` |
| Ebb | Direction arrow, direction (compass point or bearing), EBB | Navy on ebb `#E8A33D` |
| Slack | Opposed arrows, SLACK | Navy on go `#88B868` |
| Lunar eclipse | 🌘 ECLIPSE | Foam on umbra `#6B2A18` |
| Solar eclipse | Sun, SOLAR ECLIPSE | Foam on umbra `#6B2A18` |

Past rows are not dimmed. The highlight is the time cue.

### 8.5 Highlight and taps

The row nearest the scrubber's selected instant is highlighted with go green at 13%, a 2-unit go-green bar on its leading edge, and a white time. The highlight follows the scrubber continuously and is visible only when its day is open.

Tapping a row moves the scrubber to that event, using the scrubber's programmatic movement (scrubber §8).

### 8.6 Print Table and Add to Calendar

The last row of the schedule card, below the days and behind a divider like theirs, holds two actions: "Print Table" at the leading edge, with `sparkles` before the label, and "Add to Calendar" at the trailing edge in leaf. When the two do not fit on one line, at a large text size or in a language with long labels, they stack, both at the leading edge. Print Table has the identifier `printable-tables-row`, and VoiceOver reads it as "Print Table" with the value "Premium"; Add to Calendar has `add-to-calendar-row`. An online gate has no calendar ([alerts](alerts.md) §8), so its row holds Print Table alone. Every kind shows the row whenever the schedule card is shown, and where the card is hidden the row is hidden with it. An online gate with nothing stored has no schedule card, so no row. One brief exception: when a Canadian preview port (§12.1.1) receives a preview with no predictions in it, the previous preview's schedule stays up until the page rebuilds its timeline, and the row is missing until then. Android draws the same row.

Add to Calendar opens Settings' station calendars list in a sheet, with this place first ([alerts](alerts.md) §7.4).

Premium is checked on every Print Table tap. Without Premium, the tap opens the Premium sheet ([premium](premium.md)) and nothing else.

With Premium, the tap opens a sheet titled "Printable tables": a Week and Month switch at the top, then a preview of the page on white, with Done and a share button in the toolbar. The sheet opens on Week, and the switch keeps its position only while the sheet is open.

- **Week:** the seven station-local days starting at the schedule's anchor (§8.1), the same days the schedule shows.
- **Month:** the calendar month containing the anchor, from its first station-local day to its last, built with the station's calendar.

Weeks and months change on the detail, through the week-range bar (§9), not in the sheet.

The page has a header with the place name (and the month and year on a month page), the region, the time zone abbreviation or both when daylight saving changes inside the span ("PST/PDT"), the units, the datum for a tide, the source by name with the station's ID ("NOAA 9449880", or the publisher the tide database names, such as "Kartverket ANX"; a Canadian place prints "CHS" alone, since the app holds no CHS station code; a derived gate prints "Estimated from <port> tides" with its reference port's name, since CHS publishes no current predictions for it and the slack times are Slackwater's estimate), and, for a current, the flood and ebb directions. The week page lists every schedule event, eclipses included, one line each under a day heading with sunrise and sunset: Time, Event, then Height for a tide, Speed and Direction for a current, and nothing more for a derived gate. An eclipse row's time is its start, its Event reads "Lunar eclipse (peak 3:12 AM)" or "Solar eclipse (peak …)", and its value columns hold "—". An eclipse that starts on a week's last day and peaks after midnight still prints on that day. The month page has one row per day: High and Low for a tide; Slack, Max flood and Max ebb for a current; Slack for a derived gate; an eclipse is noted on its day's row. Same-direction current minima are listed as notes on the month row with their name, time, and speed, keeping them out of the maximum columns. A current month's rows print a size smaller than the rest of the page so a usual month fits one sheet, and a busy cell wraps between its times, never inside one, so the table stays within the page's width. An event between sunset and the next sunrise is shaded light grey-blue. The footer carries the station's share link (the same link the header's share button sends), the print date, and "Predictions are not observations. Not for navigation."

The preview is the PDF itself, on Letter where the locale measures in US units and on A4 elsewhere, with 36-point margins. Share writes it to a file named "<place> – Week.pdf" or "<place> – Month.pdf" and opens the system share sheet, which offers Print, Save to Files, Mail and AirDrop. The Mac's share menu has no Print, so on a Mac the toolbar adds a print button (`printable-print`, ⌘P) that opens the print panel with the same PDF. A preview, a printout and a saved file are the same pages. A month is built off the main thread, with a progress indicator in the preview until it is ready. The header's own share button is unchanged and still sends only the link (§15).

Tide, current and derived-gate pages predict any span. Two kinds print only what is already on the device, and the sheet never downloads:

- an online gate prints every stored block that falls inside the span;
- a Canadian tide port showing its downloaded preview (§12.1.1) prints the preview's coverage.

When those predictions do not cover the whole span, the page and the sheet both say which of the span's days they do cover, such as "Predictions available Nov 4 – 10 only.", listing each covered range when there are gaps. Only days inside the span are named: a preview that starts two days before today, or a stored block in another month, is cut to the span or left out. When nothing on the device falls inside the span, the note reads "No predictions available for these days." Below that note the sheet, but not the page, says where to get more: "To print more days, close this and download more below the schedule." on an online gate (§10.1), and "To print more days, close this and download the full predictions from the notice above." on a preview tide port.

## 9. Week-range bar and date picker

The bar heads the schedule card: a calendar icon, the range of the seven days shown, and a chevron. The range uses the locale's interval format, with the year only when the week, its last day, and today do not share one:

- "Aug 11 – 17"
- "Aug 28 – Sep 3"
- "Dec 29, 2026 – Jan 4, 2027"
- "11–17 août" (French)

Tapping the bar, or a date in the scrubber's day row (scrubber §6.5), opens the picker sheet "Choose a date": a graphical calendar laid out in the station's calendar and time zone, with Cancel and Show. The sheet sizes to its content so a six-week month is never clipped. Any date may be picked, past or future.

On Show:

1. the anchor becomes the picked day's station-local midnight; the week starts on the picked day, not on a calendar week boundary;
2. if the selected instant lies outside the new window, it moves to station-local noon of the picked day; and
3. the page loads that week. The online gate re-picks its downloaded window and fetches if none covers the week.

Picking does not change today or now. The Now pill appears because the selection has moved away (scrubber §10.2), and Now restores today's anchor.

## 10. Footer

### 10.1 Provenance

The footer starts with "Predictions — not for navigation" in small uppercase, then one line naming the source:

| Station | Line |
|---|---|
| NOAA tide | "<datum> chart datum. NOAA harmonic prediction." |
| NOAA subordinate tide | "<datum> chart datum. Based on <reference> tides and NOAA's published offsets; computed on this device." |
| Other tide (TICON-4, Kartverket, LINZ, DMI, Japan Coast Guard, Japan Meteorological Agency) | "<datum> chart datum. Harmonic constants from <publisher>." DMI and both Japanese agencies use their full source and editing notices. JMA also credits the TICON-4 gauge positions. The publisher comes from the station database's `source.name`. |
| Canadian tide | "<datum> chart datum. Downloaded from CHS (IWLS), then fitted and computed on this device. These are not CHS-published predictions." |
| Canadian tide, preview showing (§12.1.1) | "Official CHS tide predictions, downloaded to this device. Heights are above LLWLT chart datum." Station details' Prediction reads "Official CHS predictions". |
| NOAA current | "NOAA harmonic current prediction. Flood direction N°T. Speeds use <unit>." The unit is the word "knots" in the reader's language, translated as the unit's name on its own (Finnish "solmu", not the "solmua" that follows a number), or the symbol km/h or m/s. |
| NOAA subordinate current | "NOAA subordinate station: <reference>'s slacks and maxima, corrected by published offsets. Flood direction N°T." The reference name is omitted when it is the station's own name. |
| Canadian current | "Downloaded from CHS (IWLS), then fitted and computed on this device. These are not CHS-published predictions. Flood direction N°T." |
| Derived gate | "Slackwater estimates <gate> slack times from high and low water at <port>, using a cruising rule of thumb. CHS does not publish current predictions for this pass." |
| Online gate | "CHS-published predictions downloaded <date>. Not computed on this device." |

The legend identifies live readings and predictions. The headline follows the selected time without a second readout below the legend. Only a fresh live stretch reaches Now. Once it expires, the line ends at the last observation. The footer credits the Canadian Hydrographic Service when the chart shows CHS data. Detail reuses cached readings and fills gaps in the latest 12 hours first, then fills back to 96 hours. Gauge checks match [Favorites](list.md#65-liveness).

While a Premium tide detail draws Stillwell readings (scrubber §13.1.1), a second line follows the source line: "Live readings are smoothed from gauge measurements served by Open Waters' water levels service; they are preliminary. Gauge data: <lines>", the lines being every credit line Stillwell sent, joined by " · " in their own language. Slackwater rejects readings without source credits. See [list §6.5](list.md#65-liveness) for where the app shows the credits for cards and widgets. The disclaimer above stays as it is.

An online gate's download status sits in its own "Offline available" card above the footer, apart from the disclaimer. Its first row holds the connection symbol, the title, and the validity with any queued, retry or failure line on the trailing side. Its second row holds "Slackwater keeps about a month on this device and refreshes it whenever you're online." with Update now beside it. The validity reads "Through <date>", the last day of the stored copy in the station's time zone, which holds for that whole day, or "Expired" once that day has passed. It names a date, never a count of days left, because a countdown reads as a trial running out. The honesty card's sentence, which has no title above it, reads "Offline through <date>." The card and the Downloads row show the same validity, activity and action, stacked in the row. The card, Downloads and the honesty card all report the stored block covering today, whatever week is on screen. Without one they report the latest block that began by today, which reads "Expired"; with only later blocks they read "Not downloaded". Station details' "covers to" date is the same last day. The same online/offline connection symbol appears here and in Downloads. Update now fetches predictions from today while online; during a download the control shows progress, and offline it shows the validity and any queued or failed status. While the app has a connection, a selected or opened station whose stored copy no longer covers today downloads. One whose copy covering today reaches less than a full download ahead refreshes, at most once a station-local day for as long as the app runs; a relaunch can try once more. Low Data Mode skips the daily refresh but still downloads a station missing today. A refresh of a station that still covers today counts as ready and requests no background processing, so the download counter, the list's download strip and the system's download activity stay hidden; the station's own card and Downloads row still show its progress. If it fails, no failure or retry is shown and nothing retries until the next day. A week picked while that refresh runs is downloaded once it ends. Queued stations can be updated early without waiting for another station to finish. All manual update and retry actions cancel the previous retry countdown and reset its backoff. A pending week resumes after its scheduled backoff or a completed download if coverage is still missing. Each pending fetch cycle makes at most two attempts; its own completion cannot start another cycle. A different pending week takes over after the active cycle ends. A fetch for another week also fetches today once if today is still missing; an existing today block skips that follow-up. Preparing a manual update does not release it ahead of the requested download.

### 10.2 Report a problem

A menu, "Concerns or Feedback", offers "Station is in the wrong place", "Station name or details are wrong", and "Predictions look wrong". Each composes an email to slackwater@openwaters.io with a prompt, then "— details —", the station name and id, the selected moment with its time zone, the share link, and the app version. Without a mail app the message is copied and an alert titled "Mail unavailable" says "Your report was copied. Send it to slackwater@openwaters.io."

### 10.3 Station details

A disclosure, "Station details", collapsed by default and at least 44 units tall. Its rows are label and value:

- **Tide:** Datum, with the note "Heights are measured from chart datum. A negative value predicts less water than the charted depth."; Station; Position; Time zone; Reference with its distance, for a subordinate; Prediction; and Data downloaded, for Canadian stations.
- **Current:** Station, Position, Time zone, Flood direction, Ebb direction (°T); Mean flow ("None measured" below 0.05, otherwise speed toward flood or ebb), with the note "Mean flow is the net drift remaining after the tide averages out." for non-subordinates; Reference; Prediction; Time offsets and Speed ratios for a subordinate; Fit window and Data downloaded for Canadian gates.
- **Derived gate:** Gate, Position, Time zone, Reference, Slack lags ("N min after <port> high · M min after low"), Prediction ("Estimated slack times only. No speed prediction is available for this pass."), and the note "The curve between slack times is a guide, not a speed measurement. Only its zero crossings represent predicted times."
- **Online gate:** Gate, Position, Time zone, Reference when paired, Prediction ("CHS-published predictions downloaded for offline use; not computed on this device"), On-device fit unavailable, and Downloaded ("<date>, covers to <date>").

## 11. Nearby

A "Nearby" heading with the series filter shared with the list (list §5.2), then the six nearest stations in that series as regular station cards (list §6), with their reading, curve, or download state. A current card's reading is the water's full speed and its direction from SlackwaterKit, the published flood or ebb bearing for the speed's sign on a station without cross-flow constants (list §6.2). Below each card are its kind, "Tide" or "Current" without the provider, and the distance with a 16-point compass direction from this station. A 220-unit map frames those stations with this station marked; tapping the map away from a pin opens the full map.

The Nearby map is loaded only while some of it is in view, and its frame keeps its place otherwise. With VoiceOver on it is always loaded, so swiping past the last card reaches it. When returning to a detail, the map shows its station pins as soon as it renders in view.

Older online-current downloads can contain only the station-axis component. When full-vector data is unavailable, the detail shows a labeled approximate axis speed for now; it does not infer a slack event or comfort window. The app refreshes the download when connectivity and the retry policy allow.

## 12. Pages and cards instead of a scrubber

### 12.1 Waiting page

A Canadian station that has not downloaded shows the header (sharing the bare station link), a status card, "Predictions — not for navigation", and the shared Nearby section with its station cards, series filter, and map (§11). Nearby is available in every download state.

| State | Title | Text | Expectation | Action |
|---|---|---|---|---|
| Queued | "Next" or "3rd in line", using the list card's queue label | None | "Estimated wait: about 2 minutes." | "See all downloads" |
| Downloading | "Downloading", followed by a spinner | None | None | "See all downloads" |
| Retrying | "Retrying" | "This station's predictions didn't finish downloading. Slackwater will try again." | "Slackwater retries automatically when a connection is available." | "See all downloads" |
| Offline | "Waiting for signal" | "This station's predictions need a connection before they can download." | "Connect once to download this station for permanent offline use." | "See all downloads" |
| Failed | "Download failed" | "This station's predictions couldn't be downloaded." | "Retry this station. Once downloaded, it stays available offline." | "Retry", with "See all downloads" below the card |

Queued and downloading cards use a compact title without a status icon or explanatory headline. VoiceOver reads the queued status alongside the queue label. A downloading card shows a spinner and no estimate. A download that loses its connection shows the Offline row, before the request times out.

A derived gate uses its reference port's queue position and wait estimate. Its offline, retry, and failure messages name that port. Wait estimates read "under a minute" below 90 seconds, then "about N minutes", "about an hour", or "about N hours".

Retries are automatic, backing off from 60 seconds and doubling to a 15-minute ceiling. "See all downloads" opens the Downloads sheet.

### 12.1.1 Downloaded tide preview

An iPhone tide port becomes useful after its first seven-elapsed-day IWLS request, covering the preceding 48 hours and about five days ahead. Heights interpolate the downloaded 15-minute predictions; highs and lows come from those samples. The detail identifies these as official CHS predictions, shows “Predictions available through <date>”, and describes additional downloading separately from the available reading. The notice is centered between the scrubber and the summary cards. It says “Additional data is required to improve accuracy” above the station’s retained download progress meter, followed by the available-through date. Queued work is represented by the meter rather than a separate “more data is queued” sentence. Offline, retry, and failure messages appear when applicable, and the downloaded prediction stays visible inside its coverage.

The preview scrubber stops at the actual downloaded bounds. Date picking and tide alerts are unavailable until the full model lands. The schedule contains only downloaded turns. A completed 60-day fit replaces the preview in the same open detail, preserves the selected instant, and enables the ordinary continuous timeline. The footer and station details then identify the on-device fitted prediction. Derived gates, paired-current tides, and watch model transfer continue to require that full model.

### 12.2 Additional current downloading

A Canadian gate with a usable 60-day model keeps its scrubber visible while the remaining data downloads toward its validated full model. The centered notice sits below the scrubber and above the summary cards, matching the tide preview notice:

- “Additional data is required to improve accuracy” above the station’s retained download progress meter;
- offline, retry, or failure copy when applicable; and
- the station’s measured timing uncertainty, the bound sentence: “Slack at <gate> can differ from CHS's prediction by up to N min.”

There is no separate “Refining” or “Fast answer” UI state. The station remains in the ordinary download queue until its full model meets the quality bar. Readings remain usable during queued, interrupted, or failed additional downloads. The notice disappears when the full model lands. Until then, numeric readings retain “~” (scrubber §9.2).

On the phone, the bound sentence is secondary text, like the available-through date, both during the download and after it. Attention colour stays on the approximate readings it explains. It wraps at every text size and never truncates, since its last words carry the bound.

A bounded full model keeps the same bound sentence after downloading completes, using its year-round bound. A fit from an earlier recipe states a bound five minutes wider until the gate is fitted again. Its readings keep the approximate mark and attention colour, while the notice contains no download status or progress. Downloads lists it as downloaded. The watch shows the bound sentence without download wording.

### 12.3 Online honesty card

An online gate whose downloaded windows do not cover the week shows this card, then the link "Try <nearest gate with a model> instead" and the footer disclaimer and report menu without a provenance note. Reports use the time sent because there is no selected moment.

A gate that still covers the week on screen but is downloading the next block for an edge re-anchor (§8, scrubber §4.2) keeps its scrubber and footer and shows an amber *extending* card in the download-notice slot above the tiles (`online-extending-card`), titled by the same download state as the table below with the headline "Downloads cover about a month and can be refreshed at any time." and the same action.

| State | Title | Action |
|---|---|---|
| Never downloaded | "Download for offline use" | "Download" |
| Downloading | "Downloading", followed by a spinner | "See all downloads" |
| Waiting to retry | "Waiting to retry" | "Retry now" |
| Failed | "Download failed" | "Retry" |
| Offline | "Waiting for signal" | "Connect to download" |

While downloading, the card has no text and its action opens the Downloads sheet. In every other state, the text combines an optional translated water-context sentence with its measured failing clause. A near-bar gate says it is close to the validation bar; a missing measurement does not quote a failure number. Peak-speed differences use the person's selected speed unit. The expectation is "Downloads cover about a month and can be refreshed at any time." (offline: "Connect for a moment to download about a month of predictions."), followed by the stored window's validity when there is one, and "Slackwater will try again automatically." while a retry is pending.

A download covers 30 days from the anchor's week, and downloaded windows are kept for 60 days. The page fetches on its own when it opens online without coverage and when the connection returns.

## 13. Unavailable page

A station the catalog lists without predictions opens this page: the header without a favorite star, an explanation card, the Nearby section, and a provenance line. It has no footer disclaimer, report menu, schedule, or tiles. It deliberately gives no reason for the gap.

- "Predictions unavailable" with a lock icon, then "Slackwater doesn't have predictions for this tide station."
- "Can you help?" then "If you know who operates this station or how its data is licensed, let us know." with the action "Share station details", which composes an email titled "I can help with an unavailable station".
- "Station name from <source> (SEANOE). Its record is licensed under <licence>."

## 14. Alerts

On tide, current, and derived-gate pages, a quiet "Set an alert" line sits under the scrubber; a press held on the scrubber parks that moment and the line names it, and the line's tap opens the alert sheet (scrubber §6.5.1; alerts.md §7). The online gate, and a Canadian tide station still in preview, offer no alerts: no line, no press, and no VoiceOver "Set an alert" action. When the selection stops at the end of a source's prediction, the line's row carries the end-of-prediction notice for a confirmed cutoff, or download progress or status at a temporary edge (scrubber §12.6).

## 15. Sharing a moment

The Share button shares `https://slackwater.xyz/<tides|currents>/<slug>`. When the scrubber has moved more than 200 seconds from now (the Now pill's threshold), the link carries that instant: `/<yyyy-MM-dd'T'HH:mm±hh:mm>` in the station's UTC offset. A shared link opens the station at that instant (list §9.2). The waiting page shares the bare link.

## 16. Accessibility

- The header's three buttons have labels "Back", "Share", and "Add favorite" / "Remove favorite", and stay 44 units at every text size.
- A day header is one button whose value is "Expanded" or "Collapsed". The collapsed header’s sunrise and sunset read "Sunrise <time>" and "Sunset <time>"; when expanded, sun details remain available through the Sun card.
- A schedule row is one button whose value is its time; the pill's glyphs are hidden.
- The week-range bar reads "Showing <range>. Tap to choose a date."
- Each tile is one element; it is a button only when it has a sheet.
- Moon-sheet rows with a time are buttons.
- A status card's icon speaks the status sentence (list §6.3).
- A sheet's section titles and the Nearby heading are headings, heard in their written case. A tile's eyebrow, a row's label, and the "Predictions — not for navigation" line are not: they name a reading, not a group.
- At accessibility text sizes the station links stack, the pill column keeps room for "ECLIPSE", and every link, menu, disclosure, and card action is at least 44 units tall (48 dp on Android).
- With Reduce Motion, day disclosure and scrolling land without animation.

## 17. Reference tokens

| Token | Value |
|---|---:|
| Schedule length | 7 calendar days |
| Re-anchor rest | 600 ms |
| Share instant threshold | 200 s |
| Nearby-station link radius | 20 km |
| Nearby count | 6 |
| Nearby map height | 220 |
| Map focus zoom | 12.5 |
| Seasonal ratio, "mostly seasonal" | ≥ 3 |
| Mean flow "None measured" | < 0.05 |
| Perigee and apogee window | ± 2 days |
| New and full Moon window | ± 1.7 days |
| Quarter Moon window | ± 1.4 days |
| Eclipse look-ahead | 5 years |
| Online download | 30 days |
| Online retention | 60 days |
| Provisional fit | 60 days |
| Retry backoff | 60 s doubling, 15 min ceiling |
| Online refresh | once a day while online |
| Schedule pill column | 120 |
| Header buttons | 44 |
| Card radius | 24 |

## 18. Conformance scenarios

### Composition

1. **Tide page:** shows header, scrubber, Range and Moon, the nearby-current link when a current lies within 20 km, the schedule, the footer, collapsed Station details, and Nearby, in that order.
2. **Derived gate:** shows "Shape only / No speed", links its reference port, and lists only slacks with no values.
3. **Online gate, never downloaded:** shows the honesty card, no scrubber, no week bar, the "Try … instead" link, and the footer disclaimer and report menu; the star still works.
4. **Unavailable station:** has no star, no schedule, no tiles, and gives no reason.

### Schedule

5. **Opening:** the schedule starts at today, today's day is open, and the row nearest now is highlighted.
6. **One open day:** opening Wednesday closes Today; tapping Wednesday again closes it.
7. **Row tap:** tapping a row moves the scrubber to that event, and the highlight lands on that row.
8. **Re-anchor:** scrubbing past the end of the week and resting 600 ms moves the schedule to the selected day without moving the graph. On the online gate, resting near either end of the downloaded window moves the schedule to that day once a block covers it, and shows the extending card (§12.3) while one downloads.
9. **DST week:** the schedule still shows seven local days, each with its station-local date.
10. **Eclipses:** lunar rows show 🌘 and "Eclipse"; solar rows show a sun and "Solar Eclipse".

### Picker and Now

11. **Pick a week:** picking a date three weeks ahead moves the bar's range to start that day, centres local noon of that day, and shows the Now pill.
12. **Return:** Now restores today's range and the current instant.
13. **Date in the strip:** tapping a date in the scrubber's day row opens the picker; tapping a sunrise moves the scrubber.

### Tiles and links

14. **Provisional current:** the Next max value has a "~" and attention amber ink while the model is provisional. A bounded final model retains the mark and attention ink.
15. **Range follows the scrub:** moving across an extreme flips the caption between "low to high" and "high to low", at a station whose swing is not marked.
16. **Seasonal station:** a seasonally dominated station's Range tile reads "mostly seasonal" or "partly seasonal" and carries a calendar glyph, whatever its swing ranks.
17. **A marked swing:** a swing in the top tenth of its fortnight captions "beyond normal here", or "the fortnight's biggest" when nothing in the window goes further, and carries the span glyph. An ordinary swing carries neither.
18. **The sheet opens anywhere:** an ordinary station's Range tile is a button and its sheet leads with the three sections.
19. **A station with no bounds:** a CHS station's sheet keeps the fortnight and the year, and drops only the section measured against the station's own ends — absent rather than empty or zeroed.
20. **The next bigger swing:** tapping the first section's caption moves the scrubber to that swing and closes the sheet.
21. **A marked maximum:** a current maximum in the top tenth of its own direction's fortnight captions "Strong flood · <time>", or "Hardest flood · <time>" when nothing in the window runs harder, and keeps its time in both.
22. **The Next max sheet:** a harmonic current station's marked tile opens a sheet with the fortnight and the year sections, and no section measured against the station's ends.
23. **An online gate stays inert:** its Next max tile is not a button — nine and a half days is not a fortnight to rank against.
24. **Moon jump:** choosing "Next full" in the Moon sheet closes it and moves the scrubber to that night.
25. **Pushed link:** following "Tide at <port>" and pressing Back returns to the current page as it was.

### Waiting and sharing

26. **Waiting page fills in:** a queued Canadian station shows its place in line and becomes the tide detail when its download finishes, without navigation.
27. **Failed download:** shows "Retry"; retrying moves it to the front of the queue.
28. **Share at now:** sharing an untouched page shares the bare station link.
29. **Share a moment:** sharing after scrubbing a day ahead includes that instant in the station's offset, and opening the link lands on it.
30. **Reduce Motion:** with Reduce Motion on, opening a day shows its rows at once, and the first-run tour lands on each mark directly. The tour's moves are ordinary scrubber requests, so with Reduce Motion off each one rides or lands directly by scrubber §8, like any other request.

### Footer

31. **A Norwegian tide:** Andenes's footer names Kartverket, not TICON-4.

### Printable tables

31. **Free:** tapping Print Table without Premium opens Support Slackwater and no table.
32. **Week and month:** with Premium the sheet opens on the schedule's week; Month shows the anchor's whole month, and share offers Print and Save to Files. On a Mac the print button opens the print panel.
33. **Stored only:** an online gate's month past its stored block says "Predictions available … only." with the download hint; a gate with nothing stored has no row.

## 19. Known iOS deviations from the intended contract

These are implementation gaps, not behavior to copy:

- The share link compares the selection with the device clock rather than the page's reference now. On an untouched page left open for more than 200 seconds, Share includes an instant while the Now pill stays hidden.

Fixing one of these should update this section and add or amend a conformance scenario.

## 20. Reference implementation map

| Concern | iOS source |
|---|---|
| Shared page composition, schedule card, week bar and picker, footer, station details, station links | `Slackwater/Theme.swift` |
| Header, share link | `Slackwater/DetailHeader.swift`, `Slackwater/DeepLink.swift` |
| Tide page, Range tile | `Slackwater/TideDetailView.swift`, `Slackwater/TideLead.swift`, `Slackwater/RangeDetailSheet.swift`, `Slackwater/RangeOutlook.swift`, `Slackwater/TideStation.swift` |
| Sun card, Sun activity sheet, golden and blue hours | `Slackwater/SunSummaryCard.swift`, `Slackwater/SunDetailSheet.swift`, `Slackwater/SunOrbitView.swift`, `Slackwater/SunWindows.swift` |
| Next max tile and sheet | `Slackwater/CurrentLead.swift`, `Slackwater/CurrentDetailView.swift`, `Slackwater/MaxDetailSheet.swift`, `Slackwater/CurrentStanding.swift`, `Slackwater/CurrentStandingStore.swift` |
| Range sheet's three sections | `Slackwater/TideStanding.swift`, `Slackwater/TideStandingStore.swift`, `Slackwater/SwingFigure.swift`, `Slackwater/StandingFigure.swift`, `Slackwater/YearFigure.swift` |
| Current page, Next max | `Slackwater/CurrentDetailView.swift`, `Slackwater/CurrentLead.swift` |
| Derived gate | `Slackwater/DerivedGateDetailView.swift` |
| Online gate and its honesty card | `Slackwater/OnlineGateDetailView.swift`, `Slackwater/OnlineGates.swift` |
| Canadian routing, waiting page, amber cards, bound sentence | `Slackwater/ChsDetailView.swift`, `Slackwater/CardStatus.swift`, `Slackwater/ChsCurrentCopy.swift` |
| Unavailable page | `Slackwater/UnavailableDetailView.swift` |
| Schedule rows, day disclosure, pills | `Slackwater/TimelineStrip.swift` (`MultiDaySchedule`) |
| Summary tiles, Moon phase and tide labels, week label | `Slackwater/DetailPieces.swift` |
| Moon sheet | `Slackwater/MoonDetailSheet.swift`, `Slackwater/MoonMarks.swift` |
| Nearby | `Slackwater/NearbySection.swift` |
| Printable tables: spans, days, coverage, page HTML, sheet and PDF | `Slackwater/PrintableTables.swift`, `Slackwater/PrintableHTML.swift`, `Slackwater/PrintableSheet.swift` |
| Report a problem | `Slackwater/ReportProblem.swift` |
| Pure behavior checks | `SlackwaterTests/TimelineTests.swift`, `SlackwaterTests/StationLinkTests.swift`, `SlackwaterTests/ReportProblemTests.swift`, `SlackwaterTests/SeasonalWaterTests.swift`, `SlackwaterTests/EclipseTests.swift`, `SlackwaterTests/DetailLeadTests.swift` |
| End-to-end checks | `SlackwaterUITests/DetailAndScrubTests.swift`, `SlackwaterUITests/ListAndFavoritesTests.swift`, `SlackwaterUITests/MapSearchAndNavigationTests.swift`, `SlackwaterUITests/OfflineCoverageTests.swift`, `SlackwaterUITests/OfflineTransitionTests.swift`, `SlackwaterUITests/PrintableTablesUITests.swift` |

The watch's place page (`SlackwaterWatch/PlaceDetail.swift`) shows a reading card (scrubber §9.4), the Crown-driven strip, and a sheet with the rest of the selected day's events, "Predictions — not for navigation", and the favorite toggle. The disclaimer is in the sheet, below the fold as the phone's footer is, because the page has no row for it: on a 40mm watch the strip's hours already sit under the bottom bar. It has no week schedule, tiles, picker, provenance, or share.

## 21. Maintaining this specification

Any user-visible detail change updates this file in the same change as the reference implementation, and reviews every page kind in §3. When an implementation differs intentionally, record the deviation and its reason here, decide whether the platform or the shared contract is wrong, and add a conformance scenario for the decision.
