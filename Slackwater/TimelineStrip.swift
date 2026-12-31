// Slackwater — GPL v3. Continuous timeline beneath a fixed centerline.
// Native scrolling, tap selection, and magnetic settling at 18 points/hour.
// Chunked data and scale: TimelineChunks.swift.
// Scrubber behavior here is specified in docs/scrubber.md: update the spec in the same change as any visible change.
import Almanac
import Synchronization
import SwiftUI
import UIKit
import SlackwaterKit

/// Hands out `TimelineData.revision`. Atomic because a timeline is built on
/// whatever thread asked for it — chunk builds run off the main actor.
private let timelineRevisions = Atomic<UInt64>(0)

// MARK: - Fixed window + scale (prototype TMIN / TMAX / PPH)

/// The free `rampT(_:anchors:)` (SlackWindow.swift), which `Timeline`'s own
/// `rampT` overloads hide inside the enum. A module-qualified call names the
/// module, and the phone and the watch build this file into different ones.
private let rampAlongAnchors: @Sendable (Double, [Double]) -> Double = rampT(_:anchors:)

enum Timeline {
    /// Points per hour. Widened from 12 in the NEAPS pass: the tide track's
    /// times and heights moved off the curve into fixed bands above and below
    /// it, and those labels only ever collide with the SAME kind — high with
    /// high, low with low. The tightest real pair in a mixed-semidiurnal cycle
    /// is ~4h, which is 72pt here against a ~45pt label; at 12 it was 48pt and
    /// overprinted. A phone still shows ~22h at a glance.
    static let pph: CGFloat = 18          // points per hour
    /// The look-back, and it applies ONLY to the current week — see `window`.
    static let backHours = 48.0
    /// A week in the list. The product decision this whole spec is about; the
    /// 54 it replaced was the HTML prototype's `tableEl` TOP, never a decision.
    static let scheduleDays = 7.0
    static let scheduleHours = scheduleDays * 24          // 168
    /// Half a viewport, so the LAST listed event can still sit under the
    /// centerline instead of jamming against UIScrollView's contentOffset
    /// clamp. Tapping a schedule row scrubs the strip, and a row exactly at
    /// the strip's edge would park the centerline short of the event it names
    /// — the readout disagreeing with the row you just tapped. The old
    /// 132-vs-54 mismatch kept this property by accident; this keeps it on
    /// purpose, at the smallest width that still clears half a phone.
    static let centerPad = 12.0
    static let forwardHours = scheduleHours + centerPad   // 180
    static let magnetPts: CGFloat = pph / 4    // a quarter hour: just off an event takes it, between stays free
    /// Half the widest event label, so a mark near a loaded edge is left out rather than cut by it.
    static let labelEdgeHours = 1.5
    static let accessibilityStep: TimeInterval = 300    // one VoiceOver increment
    static let pillTarget: CGFloat = 44    // a pill's semantic hit target; the capsule is ~30
    /// No scrub change for this long is a strip at rest, and the chrome — commentary, the Now
    /// pill — comes back over it.
    static let rest: Duration = .milliseconds(450)
    /// The one-shot loading affordance: show two hours of tide/current and sky
    /// motion, then settle on the live reading before the page feels delayed.
    static let introDuration: TimeInterval = 0.65
    static func introStart(for now: Date) -> Date { now.addingTimeInterval(-2 * 3600) }
    static func introTime(from start: Date, to now: Date, elapsed: TimeInterval) -> Date {
        let progress = max(0, min(1, elapsed / introDuration))
        return start.addingTimeInterval(now.timeIntervalSince(start) * progress)
    }
    /// Opening an iPhone Duo scrubs the strip back from this far past the
    /// moment it was folded on, landing on that moment as the hinge reaches
    /// flat: about half a tide, so a high or low sweeps by.
    static let hingeLead: TimeInterval = 6 * 3600
    /// No hinge update for this long is a hinge at rest. Short of flat, the
    /// strip finishes on the moment rather than sit on a future reading.
    static let hingeSettle: TimeInterval = 0.25
    /// The rebuilt strip arrives near the posture switch, before the opening
    /// really gets going: the simulator's fold control goes quiet for 0.67 s
    /// there. Until the hinge moves past where the strip first saw it, give it
    /// this long instead.
    static let hingeFirstMove: TimeInterval = 1
    static func hingeSettled(moved: Bool, idle: TimeInterval) -> Bool {
        idle > (moved ? hingeSettle : hingeFirstMove)
    }
    /// How far through the opening the hinge is: 0 at the angle the strip
    /// first saw, 1 at flat (π radians).
    static func hingeProgress(angle: Double, from start: Double) -> Double {
        guard start < .pi else { return 1 }
        return max(0, min(1, (angle - start) / (.pi - start)))
    }

    /// How much an online gate fetches in one go. Four times the strip it
    /// needs, so ordinary paging lands in cache instead of on the network —
    /// the gates people plan a passage around are exactly the ones that must
    /// not need a signal to look at next month.
    static let onlineFetchDays = 30.0

    /// How far back fetched online blocks are kept (#67 item 6: bounded backward
    /// retention). A block ages out at the first save after it falls behind
    /// today − this; a save's own fetch is always protected (`saveOnline`'s min),
    /// so a deliberately-picked old week renders and only later saves collect it.
    static let onlineRetentionDays = 60.0

    /// The absolute domain of the speed ramp (#97), spaced equally across it.
    /// Anchored to **capability** rather than to quantiles — the move Beaufort
    /// makes, and the reason Windy's ramp reads well: the colour says what you
    /// can still do about the water, not what percentile the station is in.
    ///
    ///   0.5 kn — the fixed low end of this visual scale
    ///     3 kn — around where a paddled craft can no longer make way against it
    ///     8 kn — severe current
    ///    12 kn — red ceiling; faster water stays red
    ///
    /// Across the 842 bundled NOAA current stations that puts the median at
    /// 23% of the ramp and p90 at 56%. A linear 0→16 puts them at 14% and 31%,
    /// compressing ninety percent of stations into the bottom third — this
    /// issue's own defect, re-entering through the transfer function. A ceiling
    /// of 6 makes Sechelt and Seymour Narrows identical again, which is the
    /// failure PredictWind's 6-kt tidal layer ships today.
    ///
    /// **Hard-coded, and never derived from the stations on the device**: a
    /// runtime ceiling would make the same colour mean different speeds on
    /// different phones, which is the absolute scale gone.
    ///
    /// The middle two are estimates and want a source — Sailing Directions or
    /// small-craft guidance. They ship flagged because the ramp is an encoding
    /// rather than a computed hazard call: an anchor wrong by half a knot moves
    /// a colour, or which marks lead (current-charts §3.2), not a decision
    /// about the water.
    ///
    static let speedRampAnchorsKn = currentSpeedRampAnchorsKn

    /// Position on the speed ramp for `kn`, piecewise-linear between the
    /// anchors and clamped at both ends. Above the ceiling everything is the
    /// top colour — "beyond the top of the scale" is not a distinction worth
    /// resolving.
    static func rampT(forSpeedKn kn: Double) -> Double { widgetSpeedRampT(kn) }

    /// Tide change is a separate measurement from current speed, but uses the
    /// same global warning palette. The red ceiling is 1.8 m/hr (about
    /// 6 ft/hr), so Fundy-scale movement reaches the warning colour.
    static let tideRateRampAnchorsMHr = tideMovementRampAnchorsMHr
    static func rampT(forTideRateMHr rate: Double) -> Double {
        rampAlongAnchors(rate, tideRateRampAnchorsMHr)
    }

    /// One point of strip = 5 minutes, and UIScrollView snaps `contentOffset`
    /// to the pixel grid — so the centered-on-now strip round-trips through
    /// `scrubTime` up to ~2.5 min off before anyone has touched it. That was
    /// over the old 60 s "scrubbed away from now" threshold, which is why
    /// return-to-now could be there on arrival at some pane widths (iPad, M52).
    /// A whole point is the smallest honest answer: below it, the centerline
    /// has not visibly moved.
    static let scrubbedSeconds = 3600.0 / Double(pph)

    /// Return-to-now and pill jumps ride an animated scroll when the distance
    /// is one the eye can follow; past this it lands unanimated — a week of
    /// curve compressed into a 0.3s glide is a smear, not a return.
    static let snapJumpHours = 7 * 24.0

    /// THE window definition. Four sites used to re-derive `today ± hours`
    /// independently — day chrome, the online-gate coverage check, the
    /// UI-test seed, and the online fetch — and with a conditional back-pad
    /// they would drift. The failure mode is a coverage check that passes on
    /// a window with a hole in it, which renders as a strip with a dead zone.
    ///
    /// The 48h back-pad is UNCONDITIONAL (#67 item 1). It used to exist only when
    /// `anchor == today`, which (a) left the noon park with dead space to its left
    /// on panes wider than 432pt — the centering target is `x(t) − width/2`, and
    /// UIScrollView clamps the negative result to 0 — and (b) made the window's
    /// shape depend on exact Date equality between two `todayLocal` calls, a
    /// documented class of "two clocks answering one question" defects.
    static func window(anchor: Date) -> (start: Date, end: Date) {
        (anchor.addingTimeInterval(-backHours * 3600),
         anchor.addingTimeInterval(forwardHours * 3600))
    }

    /// Where a scrub that has come to rest re-anchors the schedule: the
    /// day it rests on, when that is outside the current anchor's window;
    /// nil inside it. The phone's details and the watch settle by this.
    static func reanchor(settledAt t: Date, anchor: Date, tz: TimeZone) -> Date? {
        let w = window(anchor: anchor)
        return t < w.start || t > w.end ? dayLocal(t, tz) : nil
    }

    /// `reanchor(settledAt:)` for a strip that ends with its window — the
    /// online gate's. Its scroll view clamps the centerline half a viewport
    /// inside either end, so a scrub there never settles outside the window
    /// and the plain rule never fires. Instead: the day it rests on, once it
    /// rests within reach of an end. The extra hour absorbs the magnet and
    /// pixel rounding at the clamp.
    static func edgeReanchor(settledAt t: Date, anchor: Date, viewportPts: CGFloat, tz: TimeZone) -> Date? {
        guard viewportPts > 0 else { return nil }
        let w = window(anchor: anchor)
        let reach = Double(viewportPts / 2 / pph) * 3600 + 3600
        guard t >= w.end.addingTimeInterval(-reach) || t <= w.start.addingTimeInterval(reach) else { return nil }
        let next = dayLocal(t, tz)
        return next == anchor ? nil : next
    }
}

/// Is the strip parked somewhere other than now? The one definition, shared by
/// all three scrubable details.
func scrubbedAway(_ scrubTime: Date, from live: Date) -> Bool {
    abs(scrubTime.timeIntervalSince(live)) > Timeline.scrubbedSeconds
}

/// The times the axis row has room to print, earliest first. Two events close
/// together — a low an hour after a shallow high — would print on top of each
/// other, so a time within `minGap` of the last one kept is dropped; the
/// schedule below still lists it. Order-independent: the input is sorted by
/// time first, so the EARLIER of a crowded pair is always the survivor.
///
/// ponytail: drops the later label. Stagger onto a second row if a station
/// ever hides something worth reading.
func thinnedAxisTimes(_ times: [Date], x: (Date) -> CGFloat, minGap: CGFloat) -> [Date] {
    var kept: [Date] = []
    var lastX = -CGFloat.greatestFiniteMagnitude
    for t in times.sorted() where x(t) - lastX >= minGap {
        lastX = x(t)
        kept.append(t)
    }
    return kept
}

// MARK: - Data: everything the strip draws, computed once per station

struct TimelineDay {
    let offset: Int          // days from the anchor (which is today only on return-to-now)
    let start: Date          // local midnight
    let sunrise: Date?
    let sunset: Date?
    var solarNoon: Date? = nil
    /// A lunar day runs 24h50m, so a calendar day can lack either one.
    let moonrise: Date?
    let moonset: Date?
}

struct TimelineData {
    /// This timeline's identity, distinct for every one ever built in this
    /// process and carried along by struct copies.
    ///
    /// The strip caches its drawn canvas and needs to know when the picture
    /// changed. A fingerprint of SHAPE — span plus sample counts — cannot
    /// answer that: rebuilding the same station over the same window with a
    /// new slack threshold, or with a refined CHS model, produces an
    /// identical span and an identical sample count and a different chart.
    /// The cache would hold the old drawing under a readout showing the new
    /// numbers: a stale green slack band is a safe-passage claim the app no
    /// longer believes. Identity cannot be defeated that way, and it needs no
    /// upkeep when a new field joins the struct.
    let revision: UInt64 = timelineRevisions.wrappingAdd(1, ordering: .relaxed).newValue
    let tz: TimeZone
    /// The local midnight this window is built around. Geometry only.
    let anchor: Date
    /// The local midnight of the session's `now`. Language and liveness only — the
    /// Today/Tomorrow labels, the now-marker, return-to-now. Never geometry.
    let today: Date
    let start: Date          // anchor - 48h, and only when the anchor is today
    let end: Date            // anchor + 180h
    let days: [TimelineDay]  // offsets -3…8 (the ends cover DST and adjoining nights)
    let tidePoints: [TidePoint]        // empty when current-only
    let tideRates: [TideRatePoint]     // index-aligned with tidePoints (#95)
    let tideExtremes: [TideExtreme]
    let currentPoints: [CurrentPoint]  // empty when tide-only
    let currentEvents: [CurrentEvent]
    var comparisonLines: [[CurrentPoint]] = []
    var predictionEnd: Date? = nil
    var hasDownloadEdge = false

    var fogEnd: Date? { hasDownloadEdge ? end : predictionEnd }
    let snapTimes: [Date]    // prototype stops(): turns + slacks/maxes + sun events + greatest eclipses

    /// Lunar eclipses with a peak inside the window and at least one contact
    /// above this station's horizon. Built ONCE, in the builders below —
    /// `SkyState.init` runs on every scrub frame and must never search — and
    /// read by the dome's moon, the schedule row and the strip's mark.
    var eclipses: [WindowEclipse] = []

    var solarEclipses: [WindowSolarEclipse] = []

    /// The workable sub-threshold window around each slack, computed ONCE here
    /// off the same `currentPoints` the strip draws (gutter spec §3). The green
    /// band on the strip and the duration in the readout are therefore the same
    /// numbers by construction, not by two call sites agreeing.
    ///
    /// Empty for a derived gate: `build(gate:)` synthesises a schematic ±1
    /// shape, and a 0.5 kn window measured off a shape would be fiction.
    let slackWindows: [(slack: Date, start: Date, end: Date)]
    /// Slack itself inside each window: the same measurement around the same
    /// slack, at `slackCoreThresholdKn(slackThreshold)`. The green marks and
    /// the lead's Slack come from these; the window's blue from the windows.
    var slackCores: [(slack: Date, start: Date, end: Date)] = []
    /// The setting used to build `slackWindows`, retained so the chart cannot
    /// render a different threshold than the duration it reports.
    var slackThreshold: Double = defaultSlackThresholdKn

    /// True when `currentPoints` is a normalized phase shape, not measured speed.
    var speedsAreSchematic = false
    /// A rotary station keeps the zero line in place of the threshold pair.
    var currentIsRotary = false

    /// The `snapTimes` that are a sunrise or sunset and nothing else, so hiding the sun marks keeps
    /// a turn, slack or eclipse that falls on the same instant.
    var sunOnlyStops: Set<Date> = []

    var hasTide: Bool { !tidePoints.isEmpty }
    var hasCurrent: Bool { !currentPoints.isEmpty }
    /// The speed the threshold pair draws at (current-charts §7.2): a measured
    /// current with the slack window on. A schematic shape has no speed, and
    /// with the window off the zero line draws instead.
    var thresholdPairKn: Double? {
        hasCurrent && !speedsAreSchematic ? slackThresholdPairKn(slackThreshold, rotary: currentIsRotary) : nil
    }
    var totalWidth: CGFloat { x(end) }

    /// The list's window: the anchor's own midnight → +7d. Deliberately
    /// NARROWER than `start…end` — the strip carries `Timeline.centerPad` more
    /// so the last listed event can still park under the centerline.
    ///
    /// This lives here rather than in the four detail views because all four
    /// were computing it identically off `today`, and the anchor change would
    /// otherwise have to land correctly in four places.
    var scheduleRange: ClosedRange<Date> {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let weekEnd = cal.date(byAdding: .day, value: Int(Timeline.scheduleDays), to: anchor)!
        return anchor...min(weekEnd, max(anchor, predictionEnd ?? weekEnd))
    }

    /// Is `t` inside the drawn window? The guard on anything positioned by
    /// absolute time rather than by the window itself.
    func contains(_ t: Date) -> Bool { t >= start && t <= end }

    func isAtFogEnd(_ time: Date) -> Bool {
        guard let fogEnd, contains(fogEnd) else { return false }
        return time >= fogEnd
    }

    func isAtPredictionEnd(_ time: Date) -> Bool {
        !hasDownloadEdge && isAtFogEnd(time)
    }

    /// The days with any part of them on the strip — the ONE definition of what
    /// day chrome draws, derived from the window so it can't drift again. It
    /// already did: a literal `offset <= 5`, correct for the 132h strip it was
    /// written against, outlived it and left days 6 and 7 with no night bands,
    /// no daylight tint, no label and no sun times — while their sun events
    /// stayed in `snapTimes`, so the magnet parked the centerline on a sunrise
    /// that was drawn nowhere.
    ///
    /// An OVERLAP test, not `contains($0.start)`: on the fall-back DST day two
    /// calendar days back is 49 hours, so a back-padded `start` lands AFTER
    /// that day's midnight and a midnight-in-window test would drop 23 visible
    /// hours of chrome — the same bug, once a year. Don't "simplify" this back
    /// to a midnight test. `day(of: start)` is the day the window opens inside,
    /// and it is visible whether its own midnight is or not. `days` runs to
    /// offset 8, which is never visible: it supplies the sunrise that closes
    /// the last visible night band.
    var visibleDays: [TimelineDay] {
        let firstStart = day(of: start)?.start ?? .distantPast
        return days.filter { $0.start >= firstStart && $0.start <= end }
    }

    /// Far enough inside both loaded edges for an event's label to draw whole.
    func clearsLabelEdges(_ t: Date) -> Bool {
        let margin = Timeline.labelEdgeHours * 3600
        return t >= start.addingTimeInterval(margin) && t <= end.addingTimeInterval(-margin)
    }

    func showsDayMark(at time: Date) -> Bool {
        fogEnd != end || time <= end.addingTimeInterval(-Timeline.labelEdgeHours * 3600)
    }

    /// Each sun event paired with the next when that is the other kind, since a sunset can fall after local midnight, before its civil day's sunrise.
    var sunSpans: [(start: Date, end: Date, daylight: Bool)] {
        let events = days.flatMap { d in
            [d.sunrise.map { (time: $0, rise: true) }, d.sunset.map { (time: $0, rise: false) }].compactMap { $0 }
        }.sorted { $0.time < $1.time }
        return zip(events, events.dropFirst()).compactMap { a, b in
            a.rise != b.rise ? (start: a.time, end: b.time, daylight: a.rise) : nil
        }
    }

    /// Where a day's name centres: on the daylight its sunrise begins, so it never lands in the night.
    func dayLabelTime(_ day: TimelineDay) -> Date {
        if let rise = day.sunrise, let span = sunSpans.first(where: { $0.daylight && $0.start == rise }) {
            return span.start.addingTimeInterval(span.end.timeIntervalSince(span.start) / 2)
        }
        return noonLocal(day.start, tz)
    }

    func x(_ t: Date) -> CGFloat {
        CGFloat(t.timeIntervalSince(start) / 3600) * Timeline.pph
    }
    func time(atX x: CGFloat) -> Date {
        start.addingTimeInterval(Double(x / Timeline.pph) * 3600)
    }

    /// `snapTimes` without sunrise and sunset when Settings hides their marks, so nothing on the phone
    /// lands on a mark drawn nowhere.
    func stops(showingSun: Bool) -> [Date] {
        var times = snapTimes
        if !showingSun || fogEnd == end {
            times.removeAll { sunOnlyStops.contains($0) && (!showingSun || !showsDayMark(at: $0)) }
        }
        if let fogEnd, contains(fogEnd), times.last != fogEnd {
            times.append(fogEnd)
        }
        return times
    }

    /// Includes a stop the rest already sits on, so the phone and the Crown both land on its exact instant.
    func magnetTarget(nearX x: CGFloat, showingSun: Bool = true) -> Date? {
        var best: (time: Date, dx: CGFloat)?
        for t in stops(showingSun: showingSun) {
            let dx = abs(self.x(t) - x)
            if dx < (best?.dx ?? .greatestFiniteMagnitude) { best = (t, dx) }
        }
        guard let best, best.dx < Timeline.magnetPts else { return nil }
        return best.time
    }

    /// The first and last drawn sample. Commentary names only stops inside it.
    var drawnSpan: ClosedRange<Date>? {
        if let a = tidePoints.first?.time, let b = tidePoints.last?.time { return a...b }
        if let a = currentPoints.first?.time, let b = currentPoints.last?.time { return a...b }
        return nil
    }

    /// The measured slack windows as the strip draws them: merged into runs.
    var windowRuns: [WindowRun] { mergedRuns(slackWindows) }

    /// The slack cores, merged into runs: the strip's green.
    var coreRuns: [WindowRun] { mergedRuns(slackCores) }

    private var slackTimes: [Date] { currentEvents.filter { $0.kind == .slack }.map(\.time) }

    /// The slacks no core holds, each drawn and timed as a dot at its instant. On a derived gate, every slack.
    var bareSlackTimes: [Date] {
        bareSlacks(slackTimes, runs: coreRuns)
    }

    /// The lead's Slack, on the same green marks the strip draws and the magnet parks on.
    func isSlack(at time: Date) -> Bool {
        readsSlack(at: time, runs: coreRuns, slacks: slackTimes)
    }

    /// Window openings, zeros in continuous windows, and uncovered slack marks.
    var slackAxisTimes: [Date] {
        slackAxisMoments(windows: windowRuns, cores: coreRuns, slacks: slackTimes, pointsPerHour: Timeline.pph)
    }

    /// A drawn window stops at its opening and closing. A core is one stop at
    /// a dot's centre, or two at a stroke's ends, and the events inside a core's
    /// dot go with it. A window too short to draw has no stops of its own.
    static func currentSnapTimes(events: [CurrentEvent],
                                 windows: [(slack: Date, start: Date, end: Date)],
                                 cores: [(slack: Date, start: Date, end: Date)]) -> [Date] {
        let coreRuns = mergedRuns(cores)
        let dots = coreRuns.filter(\.isDot)
        return events.map(\.time).filter { t in !dots.contains { $0.holdsSlack(at: t) } }
            + mergedRuns(windows).filter { !$0.isDot }.flatMap(\.snapMoments)
            + coreRuns.flatMap(\.snapMoments)
    }

    private static func mergedRuns(_ windows: [(slack: Date, start: Date, end: Date)]) -> [WindowRun] {
        mergeWindows(windows.map { SlackWindow(start: $0.start, end: $0.end) }.sorted { $0.start < $1.start }).runs
    }

    private func mergedRuns(_ windows: [(slack: Date, start: Date, end: Date)]) -> [WindowRun] {
        Self.mergedRuns(windows)
    }
    func day(of t: Date) -> TimelineDay? {
        days.last { $0.start <= t }
    }
    /// A day's real end — the next day's start. `days` is contiguous and built
    /// by calendar-day adds, so this is exact across DST, where a local day is
    /// 23 or 25 hours and `start + 86_400` misses midnight by an hour. The
    /// fallback only exists for the final offset-8 day, which is never visible.
    func dayEnd(_ day: TimelineDay) -> Date {
        if let next = days.first(where: { $0.start > day.start }) { return next.start }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal.date(byAdding: .day, value: 1, to: day.start)!
    }

    /// Linear interpolation over the drawn 10-min samples — the centerline dots
    /// must ride the curve as rendered (prototype _ser reads the same series).
    func heightAt(_ t: Date) -> Double { clamped(tidePoints, t, \.time, \.height, tidePoints.height(at: t)) }
    /// Metres per hour under the centerline, signed like `tideRates`.
    func rateAt(_ t: Date) -> Double { clamped(tideRates, t, \.time, \.rate, tideRates.rate(at: t)) }
    func velocityAt(_ t: Date) -> Double { clamped(currentPoints, t, \.time, \.speed, currentPoints.speed(at: t)) }

    /// The kit's reading, or outside the series the nearest end's value (0 when empty): the dots hold at the edge rather than vanish.
    private func clamped<T>(_ pts: [T], _ t: Date, _ time: KeyPath<T, Date>, _ value: KeyPath<T, Double>,
                            _ reading: Double?) -> Double {
        if let reading { return reading }
        guard let first = pts.first, let last = pts.last else { return 0 }
        return t < first[keyPath: time] ? first[keyPath: value] : last[keyPath: value]
    }

    /// Everything both `build` overloads need before touching tide/current/
    /// gate data: the timezone-anchored window and the per-day sun chrome.
    /// Shared so the two builds can never drift on how "today" or the sun
    /// times are computed.
    private struct DayChrome {
        let tz: TimeZone
        let anchor: Date
        let today: Date
        let start: Date
        let end: Date
        let days: [TimelineDay]
    }

    private static func dayChrome(tz: TimeZone, lat: Double, lon: Double,
                                  anchor: Date, now: Date) -> DayChrome {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let today = cal.startOfDay(for: now)   // the caller's clock, not the app's
        let w = Timeline.window(anchor: anchor)
        // -3, not the -2 the 48h back-pad suggests: the look-back spans THREE
        // calendar days whenever a spring-forward falls inside it. The day
        // after that transition is 23 hours long, so `anchor - 48h` lands an
        // hour BEFORE the second day back began — in Pacific, the two anchors
        // following each March change (e.g. 2026-03-09 and -10, start
        // 2026-03-06 23:00). A day the window reaches but `days` never built
        // draws no chrome at all, which is the 36-hour gap this branch already
        // fixed once, one hour wide and twice a year.
        //
        // Costs one `sunEvents` and one `moonEvents` call per day per build;
        // the moon's pair is only for the sky's horizon. `visibleDays` picks -3 up only
        // when the window actually reaches it, so nothing else changes. 8 is
        // the other end: never visible, it supplies the sunrise that closes
        // the last visible night band (offset 7).
        let observer = try? Observer(latitudeDeg: lat, longitudeDeg: lon)
        let days: [TimelineDay] = (-3...8).map { off in
            let d0 = cal.date(byAdding: .day, value: off, to: anchor)!
            // The civil day is bounded HERE because Almanac takes a half-open
            // UTC window and knows nothing of time zones; the widen-±1-day
            // filtering the old suncalc port needed goes away with it.
            // Calendar bounds, not +86_400: a DST-transition day is 23 or 25
            // hours, and the duration bound drops or admits events in the
            // skewed hour.
            let dayStart = cal.startOfDay(for: d0)
            let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart)!
            let sun = observer.flatMap { try? sunEvents(from: dayStart, to: dayEnd, observer: $0) } ?? []
            let moon = observer.flatMap { try? moonEvents(from: dayStart, to: dayEnd, observer: $0) } ?? []
            return TimelineDay(offset: off, start: d0,
                               sunrise: sun.first { $0.kind == .rise }?.time,
                               sunset: sun.first { $0.kind == .set }?.time,
                               solarNoon: sun.first { $0.kind == .transit }?.time,
                               moonrise: moon.first { $0.kind == .rise }?.time,
                               moonset: moon.first { $0.kind == .set }?.time)
        }
        return DayChrome(tz: tz, anchor: anchor, today: today,
                         start: w.start, end: w.end, days: days)
    }

    // Widen the event scans a touch so nothing at the edges is clipped.
    // Not private: `DerivedGateDetailView` derives its phase slacks over the
    // same padded span, and must use the same number.
    static let eventPad = 6.0 * 3600

    /// The window's eclipses, or nothing — the shared tail of both builders.
    ///
    /// This used to gate the search on a full moon actually falling in the
    /// window, because `nextLunarEclipse` scanned lunation by lunation and
    /// would walk months past the window before finding one. Almanac 0.2's
    /// range search prunes on the full moon's ecliptic latitude itself, so the
    /// gate now costs more than it saves — measured on this machine, a quiet
    /// week builds in 67.9 ms without it against 69.7 ms with, and an eclipse
    /// week 76.1 against 78.7. Deleted rather than kept "just in case": it was
    /// only ever a workaround for a version this app no longer pins.
    private static func windowEclipses(lat: Double, lon: Double,
                                       start: Date, end: Date) -> [WindowEclipse] {
        guard let observer = try? Observer(latitudeDeg: lat, longitudeDeg: lon)
        else { return [] }
        return visibleEclipses(from: start, to: end, observer: observer)
    }

    private static func windowSolarEclipses(lat: Double, lon: Double,
                                            start: Date, end: Date) -> [WindowSolarEclipse] {
        guard let observer = try? Observer(latitudeDeg: lat, longitudeDeg: lon)
        else { return [] }
        return visibleSolarEclipses(from: start, to: end, observer: observer)
    }

    /// A derived gate's strip is single-track: the schematic ±1 half-sine with
    /// slack events only. The port is the SOURCE of the slack times (engineGate
    /// reads it), never a drawn track (split-scrubbers spec §3).
    static func build(gate: DerivedGateRecord, now: Date, anchor: Date) -> TimelineData {
        build(tide: nil, current: nil, now: now, anchor: anchor, gate: gate)
    }

    /// The online-gate path: current-only strip drawn from fetched CHS/NOAA
    /// samples rather than a harmonic engine. Events come from `sampleEvents`
    /// scanning the unclipped fetched series (mirrors the padded engine scan
    /// below) so a slack/max sitting just outside the strip window still
    /// counts if it lands within the pad; only `currentPoints`/`snapTimes`
    /// clip to the visible window.
    static func build(onlinePoints: [CurrentPoint], tz: TimeZone, lat: Double, lon: Double,
                      now: Date, anchor: Date, threshold: Double = slackThresholdKn,
                      predictionEnd: Date? = nil) -> TimelineData {
        let chrome = dayChrome(tz: tz, lat: lat, lon: lon, anchor: anchor, now: now)
        let start = chrome.start, end = min(chrome.end, predictionEnd ?? chrome.end)

        let currentPoints = onlinePoints.filter { $0.time >= start && $0.time <= end }
        let currentEvents = currentEventsMatchingWater(onlinePoints, events: sampleEvents(onlinePoints)).filter {
            $0.time >= start.addingTimeInterval(-eventPad) &&
                $0.time <= min(end.addingTimeInterval(eventPad), predictionEnd ?? .distantFuture)
        }

        // Online gates DO get slack windows, unlike derived gates. The reason
        // the derived path has none is that its curve is a schematic ±1 shape,
        // so a sub-threshold window measured off it would be fiction (gutter
        // spec §3). These are fetched OFFICIAL samples — real velocities, just
        // downloaded rather than computed — so the window means exactly what it
        // means at a harmonic station. Same computation, same series the strip
        // draws.
        let (windows, cores) = measureSlacks(currentPoints, events: currentEvents, threshold: threshold)

        let sunTimes = chrome.days.filter { $0.offset <= 7 }
            .flatMap { [$0.sunrise, $0.sunset].compactMap { $0 } }
        let eclipses = windowEclipses(lat: lat, lon: lon, start: start, end: end)
        let solarEclipses = windowSolarEclipses(lat: lat, lon: lon, start: start, end: end)
        let others = currentSnapTimes(events: currentEvents, windows: windows, cores: cores)
            + eclipses.map(\.peak) + solarEclipses.map(\.peak)
        let snaps = Array(Set(others + sunTimes)).filter { $0 >= start && $0 <= end }.sorted()

        return TimelineData(tz: chrome.tz, anchor: chrome.anchor, today: chrome.today,
                            start: start, end: end, days: chrome.days,
                            tidePoints: [], tideRates: [], tideExtremes: [],
                            currentPoints: currentPoints, currentEvents: currentEvents,
                            predictionEnd: predictionEnd, snapTimes: snaps,
                            eclipses: eclipses, solarEclipses: solarEclipses,
                            slackWindows: windows, slackCores: cores, slackThreshold: threshold,
                            sunOnlyStops: Set(sunTimes).subtracting(others))
    }

    static func build(preview: ChsTidePreview, tide: TideStationRecord, now: Date, anchor: Date) -> TimelineData? {
        guard let coverage = preview.coverage else { return nil }
        let start = coverage.lowerBound, end = coverage.upperBound
        let chrome = dayChrome(tz: tide.tz, lat: tide.latitude, lon: tide.longitude, anchor: anchor, now: now)
        let points = preview.heights(from: start, to: end, step: 600)
        let rates = preview.rates(from: start, to: end, step: 600)
        let extremes = preview.extremes(from: start, to: end)
        let eclipses = windowEclipses(lat: tide.latitude, lon: tide.longitude, start: start, end: end)
        let solar = windowSolarEclipses(lat: tide.latitude, lon: tide.longitude, start: start, end: end)
        let sun = chrome.days.flatMap { [$0.sunrise, $0.sunset].compactMap { $0 } }
        let others = extremes.map(\.time) + tideFlowArrows(rates).map(\.time)
            + eclipses.map(\.peak) + solar.map(\.peak)
        let snaps = Array(Set(others + sun)).filter { coverage.contains($0) }.sorted()
        return TimelineData(tz: tide.tz, anchor: anchor, today: chrome.today, start: start, end: end,
                            days: chrome.days, tidePoints: points, tideRates: rates, tideExtremes: extremes,
                            currentPoints: [], currentEvents: [], predictionEnd: end,
                            hasDownloadEdge: true, snapTimes: snaps,
                            eclipses: eclipses, solarEclipses: solar, slackWindows: [],
                            sunOnlyStops: Set(sun).subtracting(others))
    }

    static func build(tide: TideStationRecord?, current: CurrentStationRecord?,
                      now: Date, anchor: Date, gate: DerivedGateRecord? = nil,
                      threshold: Double = slackThresholdKn) -> TimelineData {
        // The primary station names the timezone and the sky position.
        let tz = gate?.gate.tz ?? current?.tz ?? tide?.tz ?? .current
        let lat = gate?.gate.latitude ?? current?.latitude ?? tide?.latitude ?? 48.5
        let lon = gate?.gate.longitude ?? current?.longitude ?? tide?.longitude ?? -123.0
        let chrome = dayChrome(tz: tz, lat: lat, lon: lon, anchor: anchor, now: now)
        let today = chrome.today, start = chrome.start, end = chrome.end, days = chrome.days

        let pad = eventPad
        var tidePoints: [TidePoint] = []
        var tideRates: [TideRatePoint] = []
        var tideExtremes: [TideExtreme] = []
        if let tide {
            let s = tide.engineStation
            tidePoints = s.heights(from: start, to: end, step: 600)
            tideRates = s.rates(from: start, to: end, step: 600)
            tideExtremes = s.extremes(from: start.addingTimeInterval(-pad),
                                      to: end.addingTimeInterval(pad))
        }
        var currentPoints: [CurrentPoint] = []
        var currentEvents: [CurrentEvent] = []
        // Only a real current station gets windows — computed inside this
        // block (rather than behind a later `current != nil` guard) so the
        // gate branch below, which overwrites `currentPoints`/`currentEvents`
        // with schematic data, can never make windows out of that fiction.
        var windows: [(slack: Date, start: Date, end: Date)] = []
        var cores: [(slack: Date, start: Date, end: Date)] = []
        if let current {
            let s = current.engineStation
            currentPoints = s.speeds(from: start, to: end, step: 600)
            currentEvents = currentEventsMatchingWater(currentPoints, events: s.events(from: start.addingTimeInterval(-pad),
                                     to: end.addingTimeInterval(pad)), station: s)
            (windows, cores) = measureSlacks(currentPoints, events: currentEvents, threshold: threshold)
        }
        if let gate {
            let g = gate.engineGate
            let slacks = g.slacks(from: start.addingTimeInterval(-pad),
                                  to: end.addingTimeInterval(pad))
            currentEvents = slacks.map { CurrentEvent(time: $0.time, speed: 0, kind: .slack) }
            var t = start
            while t <= end {
                currentPoints.append(CurrentPoint(time: t, speed: g.schematicSigned(at: t, slacks: slacks)))
                t = t.addingTimeInterval(600)
            }
        }

        let sunTimes = days.filter { $0.offset <= 7 }
            .flatMap { [$0.sunrise, $0.sunset].compactMap { $0 } }
        // The fastest-rate moments stay magnetic: the chevrons that marked
        // them are gone, but each is now the most saturated point of the
        // rate-coloured line, and the readout's rate warning fires exactly
        // there.
        let eclipses = windowEclipses(lat: lat, lon: lon, start: start, end: end)
        let solarEclipses = windowSolarEclipses(lat: lat, lon: lon, start: start, end: end)
        let others = tideExtremes.map(\.time) + tideFlowArrows(tideRates).map(\.time)
            + currentSnapTimes(events: currentEvents, windows: windows, cores: cores)
            + eclipses.map(\.peak) + solarEclipses.map(\.peak)
        let snaps = Array(Set(others + sunTimes)).filter { $0 >= start && $0 <= end }.sorted()

        return TimelineData(tz: tz, anchor: chrome.anchor, today: today, start: start, end: end, days: days,
                            tidePoints: tidePoints, tideRates: tideRates, tideExtremes: tideExtremes,
                            currentPoints: currentPoints, currentEvents: currentEvents,
                            snapTimes: snaps, eclipses: eclipses, solarEclipses: solarEclipses,
                            slackWindows: windows,
                            slackCores: cores,
                            slackThreshold: threshold,
                            speedsAreSchematic: gate != nil,
                            currentIsRotary: current?.isRotary == true,
                            sunOnlyStops: Set(sunTimes).subtracting(others))
    }
}

extension WindowRun {
    var isDot: Bool { drawsAsDot(pointsPerHour: Timeline.pph) }
    /// A dot is one moment, so the magnet stops only at its centre.
    var snapMoments: [Date] { isDot ? [centre] : [start, end] }
    var axisMoment: Date { axisMoment(pointsPerHour: Timeline.pph) }
}

// MARK: - Vertical geometry (prototype geo())

/// Every number below the pad is a literal point, and that is why the chart's
/// own labels are the one place in this branch that keeps a fixed `.system(size:)`
/// — text scaled inside fixed-point geometry degrades by OVERPRINTING the
/// chart, not by wrapping (measured at AX5). Making the labels scale means
/// making this geometry scale with them — a real chart-layout change, not a
/// font swap. Until then the labels stay fixed; don't "finish the job" here.
///
/// Readings annotate the curve; absolute times sit below the plot.
struct TimelineGeo {
    let hasTide: Bool
    let hasCurrent: Bool
    let hasPeakTimes: Bool
    var height: CGFloat { eclipseY + 18 }
    let tideTop: CGFloat
    let tideBottom: CGFloat
    let bodyTop: CGFloat
    let curTop: CGFloat
    let curBottom: CGFloat
    let bodyBottom: CGFloat
    let tideMid: Double
    let tideSpan: Double     // half-range, padded (prototype amp*1.18)
    let maxAbsCur: Double    // prototype mxv = cur.mx*1.05

    /// The lead reading and, under it, the row of glass pills sit over this
    /// zone at the top of the strip, with the sky behind them and nothing
    /// floating over the curve. It grows with the lead's text size (spec
    /// § 15): the plot below moves down intact rather than being overprinted.
    let padTop: CGFloat
    /// This strip's plot height: `Self.plotDepth` on the phone, shorter on the watch.
    let plotDepth: CGFloat
    static let basePadTop: CGFloat = 160
    /// The pad at the current Dynamic Type size, scaled as the lead's own
    /// large-title-relative value is.
    static var scaledPadTop: CGFloat {
        UIFontMetrics(forTextStyle: .largeTitle).scaledValue(for: basePadTop)
    }
    /// The pill row's top. The pills are caption-height glass, about 30pt,
    /// so the row ends 6pt above the pad and never reaches the plot. The
    /// commentary is centred on the reading line; return-to-now sits at the
    /// edge on the side now is.
    var chromeY: CGFloat { padTop - 36 }
    /// The plot box. 10 past the pad clears a turn dot's halo. Below it come
    /// the event times, then the day and sun rows — the card
    /// graph's order, chrome under the curve rather than over it.
    /// How far the plot box runs below the sky's horizon (`bodyTop`). The
    /// sky backdrop extends this far past its horizon, under the water.
    static let plotDepth: CGFloat = 150
    /// The plot box: 10 past the pad clears a turn dot's halo.
    private static func plotBox(padTop: CGFloat, depth: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
        (padTop + 10, padTop + 10 + depth)
    }

    /// `scale` nil derives the y-mapping from everything in `data` — correct
    /// for a fixed window, and what every test renders. The infinite strip
    /// passes the store's governed scale instead: its data span slides under
    /// the viewport, and a scale derived from it would re-stretch the curve
    /// on every chunk swap.
    init(data: TimelineData, scale: TimelineScale? = nil, padTop: CGFloat = Self.scaledPadTop,
         plotDepth: CGFloat = Self.plotDepth) {
        hasTide = data.hasTide
        hasCurrent = data.hasCurrent
        hasPeakTimes = !data.hasTide && data.currentEvents.contains { $0.kind != .slack }
        self.padTop = padTop
        self.plotDepth = plotDepth
        let (plotTop, plotBottom) = Self.plotBox(padTop: padTop, depth: plotDepth)
        // ONE track box, whichever track fills it. The switch resolves a
        // hypothetical both-tracks input tide-first instead of drawing two
        // curves through each other.
        switch (hasTide, hasCurrent) {
        case (true, _):
            tideTop = plotTop; tideBottom = plotBottom
            curTop = 0; curBottom = 0
        default:
            tideTop = 0; tideBottom = 0
            curTop = plotTop; curBottom = plotBottom
        }
        // Both edges resolve tide-first, like the switch above: a both-tracks
        // input that took its top from the tide box and its bottom from the
        // empty current box would collapse the plot to nothing and drag the
        // chrome rows and the canvas height up with it.
        bodyTop = hasTide ? tideTop : curTop
        bodyBottom = hasTide ? tideBottom : curBottom
        // 1.06 / 1.05 padding live in `TimelineScale.fitting`: the readings
        // hang INWARD from each turn (CurveStyle.hangOffset toward the plot
        // middle), so the padding only has to clear the turn's dot and halo.
        let s = scale ?? TimelineScale.fitting(data)
        tideMid = s.tideMid
        tideSpan = s.tideSpan
        maxAbsCur = s.maxAbsCur
    }

    /// An alert marker's bell sits in the gap between the pill row, which ends 6 above the
    /// pad, and the plot box, 10 below it; its line starts under the bell (docs/scrubber.md §12.5).
    var alertBellY: CGFloat { padTop + 1 }
    var alertLineTop: CGFloat { padTop + 8 }
    var zeroY: CGFloat { (curTop + curBottom) / 2 }
    var curHalf: CGFloat { (curBottom - curTop) / 2 - 3 }
    var timeY: CGFloat { bodyBottom + 18 }
    var peakTimeY: CGFloat { timeY + 20 }
    var lastTimeY: CGFloat { hasPeakTimes ? peakTimeY : timeY }
    var dayY: CGFloat { lastTimeY + 26 }
    var sunY: CGFloat { dayY + 17 }
    var eclipseY: CGFloat { sunY + 14 }

    func tideY(_ h: Double) -> CGFloat {
        tideTop + (1 - CGFloat((h - (tideMid - tideSpan)) / (2 * tideSpan))) * (tideBottom - tideTop)
    }
    func curY(_ v: Double) -> CGFloat {
        zeroY - CGFloat(max(-1, min(1, v / maxAbsCur))) * curHalf
    }
}

// MARK: - The strip content (drawn once; pans under the fixed centerline)

/// The moment one of the host's alerts is for. Declared here, not with the alerts, because the
/// watch compiles this file and knows nothing of rules; it draws no marker (docs/scrubber.md §12).
struct AlertMoment: Hashable, Sendable {
    let ruleID: UUID
    let event: Date
}

/// Half the bell's width: a marker this close outside a tile still draws, so a bell astride a
/// seam gets its other half from the tile that clips it.
let alertBellHalfWidth: CGFloat = 6

/// The x of each moment inside the window the data holds whose marker touches `t0…t1`.
func alertMarkerXs(_ moments: [AlertMoment], in data: TimelineData, between t0: Date, and t1: Date) -> [CGFloat] {
    let lo = max(data.x(t0) - alertBellHalfWidth, data.x(data.start))
    let hi = min(data.x(t1) + alertBellHalfWidth, data.x(data.end))
    return moments.compactMap { m in
        let x = data.x(m.event)
        return x >= lo && x <= hi ? x : nil
    }
}

struct TimelineCanvas: View {
    let data: TimelineData
    let geo: TimelineGeo
    let imperial: Bool
    let speedUnit: String
    let now: Date
    /// The moments the station's alerts are for (docs/scrubber.md §12.5, alert markers).
    var alertMoments: [AlertMoment] = []

    /// True set bearings for this station's flood and ebb, so a max's glyph on
    /// the chart is the compass arrow the schedule pill and the readout already
    /// show — "the stream runs THIS way" — rather than an up/down arrow that
    /// only restates which side of the zero line the peak sits on. Nil on a
    /// derived gate: it knows slack times and nothing about set, and inventing
    /// a bearing there would be the schematic-curve mistake in glyph form.
    var floodDeg: Double? = nil
    var ebbDeg: Double? = nil
    /// The sky objects setting also controls sunrise and sunset in the date row.
    var showsSunMarks = true

    /// A `Canvas` renders into ONE backing texture and Metal caps that at
    /// 8192px on a side. The 228-hour strip is `228 * pph` = 4104pt wide,
    /// tripled on a 3× phone: 12312px, half again past the cap, and the entire
    /// chart would render EMPTY — no curve, no day chrome, no labels, and no
    /// error. (Caught on the NEAPS pass, at 180h × 18 = 9720px, when 180h × 12
    /// = 6480px had fit; the week widened it further. Metal refuses the texture
    /// silently and the SwiftUI overlays on top of the canvas keep drawing, so
    /// the failure looks like a layout bug rather than a texture limit.)
    ///
    /// Slicing the strip into tiles gives each its own layer, so the cap now
    /// applies per tile instead of to the whole timeline and `pph` is free to
    /// move again — five tiles at today's width. Every tile runs the same
    /// drawing code translated into strip coordinates and clipped to its own
    /// slice — the clip is what makes this safe, since the translucent night
    /// bands and area fills would otherwise stack on each other wherever two
    /// tiles overdrew.
    static let tileWidth: CGFloat = 900

    /// The twilight fade on each night band's edge: this many hours either
    /// side of sunset and sunrise. 0.75h ≈ civil twilight plus a shoulder;
    /// at 18pt/h the whole transition is 27pt.
    static let twilightHours = 0.75

    /// Which tiles exist as views. Nil mounts them all — the fixed-window
    /// behaviour, and what the render tests draw. The infinite strip mounts
    /// only the tiles near the viewport (`TimelineScrubber` recomputes this as
    /// the offset moves): each mounted tile is a Metal-backed layer, and a
    /// five-week merged span mounted whole would hold hundreds of MB of
    /// texture for pixels nobody is looking at.
    var tileRange: Range<Int>? = nil
    /// Live gauge levels over the tide (docs/scrubber.md §13.1); nil draws the prediction alone.
    var live: LiveDrawing? = nil

    var tileCount: Int { max(Int((data.totalWidth / Self.tileWidth).rounded(.up)), 1) }

    var body: some View {
        let mounted = (tileRange ?? 0..<tileCount).clamped(to: 0..<tileCount)
        ZStack(alignment: .topLeading) {
            ForEach(Array(mounted), id: \.self) { i in
                let x0 = CGFloat(i) * Self.tileWidth
                let w = min(Self.tileWidth, data.totalWidth - x0)
                Canvas { ctx, _ in
                    ctx.translateBy(x: -x0, y: 0)
                    ctx.clip(to: Path(CGRect(x: x0, y: 0, width: w, height: geo.height)))
                    draw(ctx, from: data.time(atX: x0), to: data.time(atX: x0 + w))
                }
                .frame(width: w, height: geo.height)
                .offset(x: x0)
            }
        }
        .frame(width: data.totalWidth, height: geo.height, alignment: .topLeading)
    }

    /// A tile draws its OWN hours, not the whole window. The clip already
    /// discarded everything else, so walking the full span per tile was work
    /// thrown away — invisible against a fixed 228h strip and quadratic-
    /// feeling once the window slides for weeks. Cost is now proportional to
    /// the tile.
    private func draw(_ ctx: GraphicsContext, from t0: Date, to t1: Date) {
        let fogDuration: TimeInterval = 6 * 3600
        if let end = data.fogEnd, t0 < end, t1.timeIntervalSince(end) > -fogDuration {
            ctx.drawLayer { tracks in
                drawTracks(tracks, t0, t1)
                var fog = tracks
                // Preserve the transparent sky around the tracks.
                fog.blendMode = .sourceAtop
                drawPredictionFog(fog, from: end.addingTimeInterval(-fogDuration), to: end)
            }
        } else {
            drawTracks(ctx, t0, t1)
        }
        drawDayChrome(ctx, t0, t1)
    }

    private func drawTracks(_ ctx: GraphicsContext, _ t0: Date, _ t1: Date) {
        if geo.hasTide { drawTide(ctx, t0, t1) }
        if geo.hasCurrent { drawCurrent(ctx, t0, t1) }
        drawAlertMarkers(ctx, alertMarkerXs(alertMoments, in: data, between: t0, and: t1))
    }

    private func drawPredictionFog(_ ctx: GraphicsContext, from start: Date, to end: Date) {
        let x0 = data.x(start), x1 = data.x(end)
        let top = geo.alertLineTop
        let area = CGRect(x: x0, y: top, width: x1 - x0, height: geo.bodyBottom - top)
        ctx.fill(Path(area), with: .linearGradient(
            Gradient(colors: [SN.canvas.opacity(0), SN.canvas.opacity(0.85)]),
            startPoint: CGPoint(x: x0, y: top), endPoint: CGPoint(x: x1, y: top)))
    }

    /// An alert's moment: a hairline through the plot with a filled bell at its top, in the pad
    /// between the pill row and the plot, in foam like the strip's own labels: green inside the
    /// plot is slack evidence and the sun colour is the sun chrome. Over the tracks, under the
    /// day chrome (docs/scrubber.md §12.5).
    private func drawAlertMarkers(_ ctx: GraphicsContext, _ xs: [CGFloat]) {
        let top = geo.alertLineTop, bottom = geo.bodyBottom
        for x in xs {
            ctx.fill(Path(CGRect(x: x - 0.75, y: top, width: 1.5, height: bottom - top)),
                     with: .color(SN.foam.opacity(0.55)))
            ctx.draw(Text(Image(systemName: "bell.fill"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(SN.foam.opacity(0.9)),
                     at: CGPoint(x: x, y: geo.alertBellY), anchor: .center)
        }
    }

    /// The samples inside `t0…t1`, plus one either side so a curve crossing
    /// the tile edge is drawn from off-canvas rather than starting at it.
    /// Binary search: this runs per tile per render.
    private func window<T>(_ pts: [T], _ time: (T) -> Date, _ t0: Date, _ t1: Date) -> ArraySlice<T> {
        guard !pts.isEmpty else { return pts[pts.startIndex..<pts.startIndex] }
        var lo = 0, hi = pts.count
        while lo < hi {
            let m = (lo + hi) / 2
            if time(pts[m]) < t0 { lo = m + 1 } else { hi = m }
        }
        var lo2 = lo, hi2 = pts.count
        while lo2 < hi2 {
            let m = (lo2 + hi2) / 2
            if time(pts[m]) <= t1 { lo2 = m + 1 } else { hi2 = m }
        }
        return pts[max(lo - 1, 0)..<min(lo2 + 1, pts.count)]
    }

    // MARK: Card-look primitives, shared by both tracks

    /// Where `now` falls on the strip: 0 when it is before the window (an
    /// anchored month out — everything is forecast), the full width when it
    /// is after it (everything is past).
    private var nowX: CGFloat {
        now <= data.start ? 0 : now >= data.end ? data.totalWidth : data.x(now)
    }

    /// A label or dot for a moment already passed fades like the past line.
    private func fade(_ t: Date) -> Double { t < now ? CurveStyle.pastLabelFade : 1 }

    /// The past/future split for every stroke on the strip (`CurveDrawing`).
    private func strokeSplitAtNow(_ ctx: GraphicsContext, _ path: Path,
                                  with shading: GraphicsContext.Shading,
                                  lineWidth: CGFloat = CurveStyle.lineWidth) {
        CurveDrawing.strokeSplitAtNow(ctx, path, with: shading, nowX: nowX,
                                      width: data.totalWidth, height: geo.height, lineWidth: lineWidth)
    }

    private func drawNowDot(_ ctx: GraphicsContext, at p: CGPoint, color: Color) {
        guard data.contains(now) else { return }
        CurveDrawing.nowDot(ctx, at: p, color: color)
    }

    /// The axis times on the bottom row, faded when passed.
    ///
    /// Thinned over the WHOLE window, then drawn per tile. Thinning carries
    /// state from the first label on — which survives is a function of what
    /// came before it — so thinning a tile's slice in isolation would let one
    /// tile keep a label its neighbour drops, and a label would blink as it
    /// crossed a seam. Only the drawing is per-tile.
    ///
    /// `tint` colours a time by what happens at it — a tide's high or low —
    /// and sets it larger but light, so the colour carries it without the
    /// weight pulling the eye; untinted times stay quiet foam.
    private func axisTimes(_ ctx: GraphicsContext, _ times: [Date], _ t0: Date, _ t1: Date,
                           y: CGFloat? = nil, tint: ((Date) -> Color)? = nil) {
        // A time is centred on its moment, so one just off the tile still
        // prints half a label into it: widen by the thinning gap, which no
        // label is wider than, or the seam clips it.
        let minGap: CGFloat = 64
        let x0 = data.x(t0) - minGap, x1 = data.x(t1) + minGap
        for t in thinnedAxisTimes(times, x: data.x, minGap: minGap) where data.x(t) >= x0 && data.x(t) <= x1 {
            let font: Font = tint == nil
                ? .system(size: 12, weight: .medium).monospacedDigit()
                : .system(size: 14, weight: .regular).monospacedDigit()
            let color = tint.map { $0(t).opacity(fade(t)) } ?? SN.foam.opacity(0.7 * fade(t))
            ctx.draw(Text(chartTime(t, data.tz)).font(font).foregroundStyle(color),
                     at: CGPoint(x: data.x(t), y: y ?? geo.timeY), anchor: .center)
        }
    }

    // Day labels and sun markers — continuous across midnight.
    private func drawDayChrome(_ ctx: GraphicsContext, _ t0: Date, _ t1: Date) {
        // A day's chrome hangs off its daylight midpoint and its sun times, so
        // a day whose midnight is off-tile can still print into it: widen by a
        // day either side rather than testing the day's own start.
        let from = t0.addingTimeInterval(-24 * 3600), to = t1.addingTimeInterval(24 * 3600)
        for day in data.visibleDays where day.start >= from && day.start <= to {
            // Day label at the daylight midpoint, not clock noon: the tint
            // band is what the label names, and clock noon sits toward
            // sunrise all DST season. Fixed size, not `.caption2` — chart
            // labels do not scale (current spec §7.5).
            let labelTime = data.dayLabelTime(day)
            if data.showsDayMark(at: labelTime) {
                let labelX = data.x(labelTime)
                ctx.draw(Text(relativeDayLabel(day.start, data.tz, today: data.today))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(SN.foam.opacity(0.85)),
                         at: CGPoint(x: labelX, y: geo.dayY),
                         anchor: .center)
                ctx.draw(Text(monthDay(day.start, data.tz))
                            .font(.system(size: 10, weight: .medium).monospaced())
                            .foregroundStyle(SN.foam.opacity(0.48)),
                         at: CGPoint(x: labelX, y: geo.dayY + 17),
                         anchor: .center)
            }
            for (t, systemImage) in [(day.sunrise, "sunrise"), (day.sunset, "sunset")] where showsSunMarks {
                guard let t, data.showsDayMark(at: t) else { continue }
                let x = data.x(t)
                ctx.draw((Text(Image(systemName: systemImage)) + Text(" \(cardTime(t, data.tz))"))
                            .font(.system(size: 11, weight: .medium).monospaced())
                            .foregroundStyle(SN.sunrise),
                         at: CGPoint(x: x, y: geo.sunY), anchor: .center)
            }
        }
        drawEclipses(ctx, t0, t1)
    }

    /// The eclipse glyph sits below sun times so a peak near sunrise cannot overprint them.
    private func drawEclipses(_ ctx: GraphicsContext, _ t0: Date, _ t1: Date) {
        let peaks = data.eclipses.map(\.peak) + data.solarEclipses.map(\.peak)
        for peak in peaks where data.contains(peak) && peak >= t0 && peak <= t1 {
            ctx.draw(Text(verbatim: "🌘").font(.system(size: 6.5)),
                     at: CGPoint(x: data.x(peak), y: geo.eclipseY), anchor: .center)
        }
    }

    private func drawTide(_ ctx: GraphicsContext, _ t0: Date, _ t1: Date) {
        let points = window(data.tidePoints, { $0.time }, t0, t1)
        guard let first = points.first, let last = points.last else { return }
        var line = Path()
        for (i, p) in points.enumerated() {
            let pt = CGPoint(x: data.x(p.time), y: geo.tideY(p.height))
            i == 0 ? line.move(to: pt) : line.addLine(to: pt)
        }
        // The slice's own edges close every filled shape below. Closing at
        // 0 / totalWidth instead would drag each fill across the whole
        // window — correct under the clip, and increasingly wasteful.
        let xa = data.x(first.time), xb = data.x(last.time)
        seaBase(ctx, under: line, floor: geo.tideBottom, from: xa, to: xb)
        // The card's fill below chart datum only (CurveDrawing.datumFill): no
        // blue above it, so the day and night shading lies on the bare sea
        // and a tide day reads as dark as a current day.
        let datumY = geo.tideY(0)
        var area = line
        area.addLine(to: CGPoint(x: xb, y: datumY))
        area.addLine(to: CGPoint(x: xa, y: datumY))
        area.closeSubpath()
        // The datum fade keys on the LOWEST water in the window, not in this
        // tile: a per-tile minimum would step the gradient at every seam.
        let lowest = data.tidePoints.lazy.map(\.height).min() ?? 0
        CurveDrawing.datumFill(ctx, area, plotTop: geo.tideTop, plotBottom: geo.tideBottom,
                               width: data.totalWidth, datumY: datumY, lowestY: geo.tideY(lowest),
                               fillsAboveDatum: false)
        nightShade(ctx, under: line, from: xa, to: xb, t0, t1)

        // Chart datum, the reference every printed height is quoted against.
        // Drawn only when datum is inside the plotted span; a week where the
        // tide never drops near it would otherwise get a rule pinned to an
        // edge it isn't at.
        if 0 > geo.tideMid - geo.tideSpan && 0 < geo.tideMid + geo.tideSpan {
            CurveDrawing.referenceLine(ctx, at: datumY, width: data.totalWidth)
        }

        // Rate of rise as line colour (#95): the past fade applies on top.
        // Sliced with the line it colours — the gradient still spans the full
        // width, so every stop keeps its absolute x and the colour under the
        // curve is identical whichever tile drew it.
        let runs = live?.runs.filter { $0.to >= t0 && $0.from <= t1 } ?? []
        let front = live?.front ?? false
        if !front { for run in runs { drawLiveRun(ctx, run, front: false) } }
        let rates = window(data.tideRates, { $0.time }, t0, t1).map { (x: data.x($0.time), rate: $0.rate) }
        if front, !runs.isEmpty {
            // In front, the prediction gives way wherever the gauge speaks, easing out as the live line eases in.
            ctx.drawLayer { layer in
                CurveDrawing.tideLine(layer, line, rates: rates, nowX: nowX, width: data.totalWidth, height: geo.height)
                var cut = layer
                cut.blendMode = .destinationOut
                for run in runs { cut.fill(Path(liveBand(run)), with: liveEase(run, .black)) }
            }
        } else {
            CurveDrawing.tideLine(ctx, line, rates: rates, nowX: nowX, width: data.totalWidth, height: geo.height)
        }
        if front {
            for run in runs {
                // The dashed prediction must not interrupt the solid stroke where the two agree.
                drawGhost(ctx, run)
                drawLiveRun(ctx, run, front: true)
            }
        }

        // Turns: a dot on the curve, the reading hanging off it toward the
        // plot middle with the to-bar arrow nearest the dot — the same rule
        // the current peaks follow — and the time on the bottom row. Teal
        // for a high and amber for a low, as on the card. No unit: the lead
        // reading carries it once.
        // A turn's label hangs off its dot, so a turn just off the tile can
        // still print into it: the slice, not a strict tile test.
        let turns = window(data.tideExtremes, { $0.time }, t0, t1)
        for e in turns where data.clearsLabelEdges(e.time) {
            let p = CGPoint(x: data.x(e.time), y: geo.tideY(e.height))
            let high = e.kind == .high
            let f = fade(e.time)
            let tint = (high ? SN.graphHigh : SN.graphLow).opacity(f)
            CurveDrawing.dot(ctx, at: p, color: tint)
            CurveDrawing.hangLabel(ctx, at: p, toward: high ? 1 : -1,
                                   value: formatHeight(e.height, imperial: imperial),
                                   glyph: .toBar(high: high), tint: tint, ink: SN.foam.opacity(f),
                                   valueFontSize: CurveStyle.stripValueFontSize)
        }
        let highs = Set(data.tideExtremes.filter { $0.kind == .high }.map(\.time))
        axisTimes(ctx, data.tideExtremes.map(\.time).filter(data.clearsLabelEdges), t0, t1,
                  tint: { highs.contains($0) ? SN.graphHigh : SN.graphLow })

        if let newest = live?.runs.last, newest.to >= t0, newest.from <= t1 { drawLiveEnd(ctx, newest) }
        if now >= t0, now <= t1 {
            let liveNow = live?.level(at: now)
            drawNowDot(ctx, at: CGPoint(x: data.x(now), y: geo.tideY(liveNow ?? data.heightAt(now))),
                       color: liveNow == nil ? SN.graphLine : SN.paper)
        }
    }

    /// This station's set for one direction, nil on a derived gate.
    private func deg(_ flood: Bool) -> Double? { flood ? floodDeg : ebbDeg }

    // MARK: Live readings

    /// A stretch's full height, from its first moment to the last it speaks for.
    private func liveBand(_ run: LiveDrawing.Run) -> CGRect {
        let xa = data.x(run.from), xb = data.x(run.to)
        return CGRect(x: xa, y: 0, width: xb - xa, height: geo.height)
    }

    /// `color` clear at the stretch's start, full over the rest, reached across its oldest part.
    private func liveEase(_ run: LiveDrawing.Run, _ color: Color) -> GraphicsContext.Shading {
        let xa = data.x(run.from), xb = data.x(run.to)
        let ramp = max(xa + (xb - xa) * CurveStyle.liveFadeIn, xa + 1)
        return .linearGradient(Gradient(colors: [color.opacity(0), color]),
                               startPoint: CGPoint(x: xa, y: 0), endPoint: CGPoint(x: ramp, y: 0))
    }

    private func livePath(_ run: LiveDrawing.Run) -> Path {
        var path = Path()
        for (i, p) in run.points.enumerated() {
            let pt = CGPoint(x: data.x(p.time), y: geo.tideY(p.level))
            i == 0 ? path.move(to: pt) : path.addLine(to: pt)
        }
        return path
    }

    /// In front: the line and a soft fill beneath it. Behind: a thin, dim line under the prediction.
    private func drawLiveRun(_ ctx: GraphicsContext, _ run: LiveDrawing.Run, front: Bool) {
        let line = livePath(run)
        ctx.drawLayer { layer in
            if front {
                var area = line
                area.addLine(to: CGPoint(x: data.x(run.to), y: geo.tideBottom))
                area.addLine(to: CGPoint(x: data.x(run.from), y: geo.tideBottom))
                area.closeSubpath()
                layer.fill(area, with: .linearGradient(
                    Gradient(colors: [SN.paper.opacity(CurveStyle.liveFillTop), SN.paper.opacity(CurveStyle.liveFillBottom)]),
                    startPoint: CGPoint(x: 0, y: geo.tideTop), endPoint: CGPoint(x: 0, y: geo.tideBottom)))
                if !run.heat.isEmpty {
                    var band = line
                    for point in run.points.reversed() {
                        band.addLine(to: CGPoint(x: data.x(point.time), y: geo.tideY(data.heightAt(point.time))))
                    }
                    band.closeSubpath()
                    let duration = run.to.timeIntervalSince(run.from)
                    let stops = run.heat.map { stop in
                        Gradient.Stop(color: stop.ramp.map { SN.speedColour($0).opacity(0.56) } ?? .clear,
                                      location: stop.time.timeIntervalSince(run.from) / duration)
                    }
                    layer.fill(band, with: .linearGradient(Gradient(stops: stops),
                        startPoint: CGPoint(x: data.x(run.from), y: 0),
                        endPoint: CGPoint(x: data.x(run.to), y: 0)))
                }
            }
            layer.stroke(line, with: .color(SN.paper.opacity(front ? 1 : CurveStyle.liveBehindOpacity)),
                         style: StrokeStyle(lineWidth: front ? CurveStyle.liveLineWidth : CurveStyle.liveBehindWidth,
                                            lineCap: .round, lineJoin: .round))
            // The oldest part eases in, as the prediction it replaces eases out.
            var ease = layer
            ease.blendMode = .destinationIn
            ease.fill(Path(liveBand(run)), with: liveEase(run, .black))
        }
    }

    /// Where the gauge speaks, the prediction stays as a faint dashed trace to compare against.
    private func drawGhost(_ ctx: GraphicsContext, _ run: LiveDrawing.Run) {
        var path = Path()
        for (i, p) in window(data.tidePoints, { $0.time }, run.from, run.to).enumerated() {
            let pt = CGPoint(x: data.x(p.time), y: geo.tideY(p.height))
            i == 0 ? path.move(to: pt) : path.addLine(to: pt)
        }
        var ghost = ctx
        ghost.clip(to: Path(liveBand(run)))
        ghost.stroke(path, with: liveEase(run, SN.graphLine.opacity(CurveStyle.liveGhostOpacity)),
                     style: StrokeStyle(lineWidth: CurveStyle.liveGhostWidth, lineCap: .round,
                                        dash: CurveStyle.liveGhostDash))
    }

    /// The newest stretch's end: a dotted drop back to the prediction at now, or a ring where the gauge went quiet.
    private func drawLiveEnd(_ ctx: GraphicsContext, _ run: LiveDrawing.Run) {
        guard let last = run.points.last else { return }
        let x = data.x(last.time), y = geo.tideY(last.level)
        if last.time >= now, let predicted = live?.predictedAtEnd {
            var drop = Path()
            drop.move(to: CGPoint(x: x, y: y))
            drop.addLine(to: CGPoint(x: x, y: geo.tideY(predicted)))
            ctx.stroke(drop, with: .color(SN.paper.opacity(CurveStyle.liveDropOpacity)),
                       style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: CurveStyle.liveDropDash))
        } else {
            let r = CurveStyle.liveEndRadius
            let ring = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            ctx.fill(ring, with: .color(SN.canvas))
            ctx.stroke(ring, with: .color(SN.paper), lineWidth: 2)
        }
    }

    /// The water: opaque page colour from the curve down to the plot's floor.
    /// The sky backdrop runs on behind the plot so a body's glow can reach
    /// the water, and the translucent fills above would otherwise let it
    /// through.
    private func seaBase(_ ctx: GraphicsContext, under line: Path, floor: CGFloat,
                         from xa: CGFloat, to xb: CGFloat) {
        var sea = line
        sea.addLine(to: CGPoint(x: xb, y: floor))
        sea.addLine(to: CGPoint(x: xa, y: floor))
        sea.closeSubpath()
        ctx.fill(sea, with: .color(SN.canvas))
    }

    /// Daylight under the curve, painted after the fill so the dark reaches
    /// the line: one band per NIGHT, sunset to the sunrise that follows it,
    /// and a faint tint per daylight, each fading across
    /// twilight — a hard edge at sunset read as a rectangle pasted onto the
    /// chart. The fades land on the sun events and nothing abuts at midnight.
    /// Clipped under the curve, so the line is the shade's top edge at every
    /// x, and faded out from mid-plot to the strip's bottom edge so the shade
    /// sinks into the page through the axis rows instead of ending on the
    /// plot floor. `data.days` rather than `visibleDays`: the night before
    /// the first visible sunrise belongs to a day off the strip, and the tile
    /// clip discards what is off-canvas.
    /// ponytail: two states with a fixed twilight ramp. Sample the sun's
    /// altitude hourly through `skyPaint` if the ramp reads wrong against the
    /// sky at high latitudes, where twilight runs long.
    private func nightShade(_ ctx: GraphicsContext, under line: Path,
                            from xa: CGFloat, to xb: CGFloat, _ t0: Date, _ t1: Date) {
        var under = line
        under.addLine(to: CGPoint(x: xb, y: geo.height))
        under.addLine(to: CGPoint(x: xa, y: geo.height))
        under.closeSubpath()
        var water = ctx
        water.clipToLayer { mask in
            mask.fill(under, with: .linearGradient(
                Gradient(stops: [.init(color: .white, location: 0),
                                 .init(color: .white, location: 0.35),
                                 .init(color: .white.opacity(0), location: 1)]),
                startPoint: CGPoint(x: 0, y: geo.bodyTop), endPoint: CGPoint(x: 0, y: geo.height)))
        }
        let fadeW = CGFloat(Self.twilightHours) * Timeline.pph
        func fadedBand(from a: CGFloat, to b: CGFloat, color: Color, opacity: Double) {
            guard b > a else { return }
            let rect = CGRect(x: a - fadeW, y: 0, width: (b - a) + 2 * fadeW, height: geo.height)
            let ramp = min(2 * fadeW / rect.width, 0.5)
            water.fill(Path(rect), with: .linearGradient(
                Gradient(stops: [
                    .init(color: color.opacity(0), location: 0),
                    .init(color: color.opacity(opacity), location: ramp),
                    .init(color: color.opacity(opacity), location: 1 - ramp),
                    .init(color: color.opacity(0), location: 1),
                ]),
                startPoint: CGPoint(x: rect.minX, y: 0), endPoint: CGPoint(x: rect.maxX, y: 0)))
        }
        // A band's fade reaches past its sun events, so one ending just off this tile still tints it.
        let fade = Self.twilightHours * 3600
        let spans = data.sunSpans.filter {
            $0.end.addingTimeInterval(fade) >= t0 && $0.start.addingTimeInterval(-fade) <= t1
        }
        for night in spans where !night.daylight {
            fadedBand(from: data.x(night.start), to: data.x(night.end), color: SN.night, opacity: 0.7)
        }
        for day in spans where day.daylight {
            fadedBand(from: data.x(day.start), to: data.x(day.end), color: Color(hex: 0xA8CAE0), opacity: 0.22)
        }
    }

    /// Each run the tile touches as a sub-path of the curve. Walks THIS TILE's
    /// samples, not the window's, once per run it touches: the window-wide scan
    /// was the strip's worst cost, a full pass per run per tile.
    /// Every run whose mark reaches the tile: a stroke's round cap and its gap
    /// spill past the run's own ends, and a tile that skipped a run just over
    /// its seam left that gap cut square at the seam.
    private func runSegments(_ runs: [WindowRun], _ points: ArraySlice<CurrentPoint>,
                             _ t0: Date, _ t1: Date) -> [Path] {
        let reach = TimeInterval(CurveStyle.runWidth / 2 + CurveStyle.haloGap) / Timeline.pph * 3600
        var groups: [[CurrentPoint]] = []
        for p in points {
            if p.hasUnknownAxis { groups.append([]); continue }
            if groups.isEmpty { groups.append([]) }
            groups[groups.count - 1].append(p)
        }
        return runs.filter { $0.end >= t0.addingTimeInterval(-reach) && $0.start <= t1.addingTimeInterval(reach) }
            .flatMap { run in
                groups.compactMap { group -> Path? in
                    guard let first = group.first, let last = group.last else { return nil }
                    let start = max(run.start, first.time), end = min(run.end, last.time)
                    guard start < end else { return nil }
                    var seg = Path()
                    seg.move(to: CGPoint(x: data.x(start), y: geo.curY(data.velocityAt(start))))
                    for p in group where p.time > start && p.time < end {
                        seg.addLine(to: CGPoint(x: data.x(p.time), y: geo.curY(p.speed)))
                    }
                    seg.addLine(to: CGPoint(x: data.x(end), y: geo.curY(data.velocityAt(end))))
                    return seg
                }
            }
    }

    private func drawCurrent(_ ctx: GraphicsContext, _ t0: Date, _ t1: Date) {
        let points = window(data.currentPoints, { $0.time }, t0, t1)
        var groups: [[CurrentPoint]] = []
        for p in points {
            if p.hasUnknownAxis { groups.append([]); continue }
            if groups.isEmpty { groups.append([]) }
            groups[groups.count - 1].append(p)
        }
        groups = groups.filter { $0.count > 1 }
        guard !groups.isEmpty else { return }
        var line = Path()
        for group in groups {
            line.move(to: CGPoint(x: data.x(group[0].time), y: geo.curY(group[0].speed)))
            for p in group.dropFirst() { line.addLine(to: CGPoint(x: data.x(p.time), y: geo.curY(p.speed))) }
        }
        // Merged over the whole window — runs join across a seam, and the
        // axis labels must see every one of them or they would disagree from
        // tile to tile. Only the drawn segments are cut to the tile.
        // The run segments, built before the line because the line clips
        // itself around the windows.
        let segs = runSegments(data.windowRuns, points, t0, t1)
        // A schematic shape keeps its slack dot on the zero line, drawn with the events below.
        let bare = data.speedsAreSchematic ? [] : data.bareSlackTimes.filter(data.contains)
        let coreSegs = runSegments(slackStrokes(cores: data.coreRuns, bare: bare, pointsPerHour: Timeline.pph),
                                   points, t0, t1)
        for group in groups {
            guard let first = group.first, let last = group.last else { continue }
            let xa = data.x(first.time), xb = data.x(last.time)
            var part = Path()
            part.move(to: CGPoint(x: xa, y: geo.curY(first.speed)))
            for p in group.dropFirst() { part.addLine(to: CGPoint(x: data.x(p.time), y: geo.curY(p.speed))) }
            seaBase(ctx, under: part, floor: geo.curBottom, from: xa, to: xb)
            var area = part
            area.addLine(to: CGPoint(x: xb, y: geo.zeroY))
            area.addLine(to: CGPoint(x: xa, y: geo.zeroY))
            area.closeSubpath()
            CurveDrawing.zeroFill(ctx, area, plotTop: geo.curTop, plotBottom: geo.curBottom, zeroY: geo.zeroY)
            nightShade(ctx, under: part, from: xa, to: xb, t0, t1)
        }

        if !data.speedsAreSchematic {
            CurveDrawing.slackLines(ctx, pair: data.thresholdPairKn.map { (geo.curY($0), geo.curY(-$0)) },
                                    zeroY: geo.zeroY, width: data.totalWidth)
        }

        // Comparison mode reserves solid blue for NOAA to match its legend.
        if data.speedsAreSchematic || !data.comparisonLines.isEmpty {
            strokeSplitAtNow(ctx, line, with: .color(SN.graphLine))
        } else {
            CurveDrawing.currentLine(ctx, line,
                                     slackRuns: segs + coreSegs,
                                     samples: points.map { (x: data.x($0.time), speedKn: $0.speed) },
                                     nowX: nowX, width: data.totalWidth, height: geo.height)
        }

        #if STILLWELL_COMPARISON
        for (index, series) in data.comparisonLines.enumerated() {
            let samples = window(series, { $0.time }, t0, t1)
            guard let first = samples.first else { continue }
            var path = Path()
            path.move(to: CGPoint(x: data.x(first.time), y: geo.curY(first.speed)))
            for point in samples.dropFirst() {
                path.addLine(to: CGPoint(x: data.x(point.time), y: geo.curY(point.speed)))
            }
            let style = ComparisonInk.style(index)
            CurveDrawing.strokeSplitAtNow(ctx, path, with: .color(.black.opacity(0.4)),
                                          nowX: nowX, width: data.totalWidth, height: geo.height, stroke: style.outline)
            CurveDrawing.strokeSplitAtNow(ctx, path, with: .color(style.color),
                                          nowX: nowX, width: data.totalWidth, height: geo.height, stroke: style.stroke)
        }
        #endif

        // The run is the mark (spec §5.2): the line itself turns the window
        // colour between each window's interpolated edges, then the go colour
        // across the slack inside it (CurveDrawing.windows, .runs).
        CurveDrawing.windows(ctx, segs, nowX: nowX, width: data.totalWidth, height: geo.height)
        CurveDrawing.runs(ctx, coreSegs, nowX: nowX, width: data.totalWidth, height: geo.height)

        axisTimes(ctx, data.slackAxisTimes.filter(data.clearsLabelEdges), t0, t1, tint: { _ in SN.go })
        if geo.hasPeakTimes {
            axisTimes(ctx, data.currentEvents.filter { $0.kind != .slack }.map(\.time).filter(data.clearsLabelEdges),
                      t0, t1, y: geo.peakTimeY)
        }

        // A max's speed label hangs off its peak, so the slice (one event
        // either side) rather than a strict tile test.
        for e in window(data.currentEvents, { $0.time }, t0, t1) {
            let x = data.x(e.time)
            switch e.kind {
            case .slack:
                if data.speedsAreSchematic {
                    guard data.clearsLabelEdges(e.time) else { continue }
                    CurveDrawing.dot(ctx, at: CGPoint(x: x, y: geo.zeroY),
                                     color: SN.go.opacity(fade(e.time)))
                }
            case .maxFlood, .maxEbb, .minFlood, .minEbb:
                guard data.clearsLabelEdges(e.time) else { continue }
                // No dot at any station (§5.4). The speed hangs off
                // the peak, below a crest and above a trough,
                // with the set arrow nearest the peak, in the reading's own
                // ink — the fill and the line say nothing about direction,
                // and neither does the arrow's colour. No unit: the lead
                // reading carries it once; a schematic shape has none to print.
                let flood = e.kind.isFlood
                let ink = SN.foam.opacity(fade(e.time))
                CurveDrawing.hangLabel(ctx, at: CGPoint(x: x, y: geo.curY(e.speed)),
                                       toward: maxHangToward(speed: e.speed,
                                                             before: data.velocityAt(e.time.addingTimeInterval(-600))),
                                       value: data.speedsAreSchematic ? nil : formatSpeed(abs(e.speed), unit: speedUnit),
                                       glyph: deg(flood).map { .set(deg: $0) }, tint: ink, ink: ink,
                                       valueFontSize: CurveStyle.stripValueFontSize)
            }
        }

        if now >= t0, now <= t1, groups.contains(where: { $0.first!.time <= now && now <= $0.last!.time }) {
            drawNowDot(ctx, at: CGPoint(x: data.x(now), y: geo.curY(data.velocityAt(now))), color: SN.paper)
        }
    }
}

/// "Today" / "Tomorrow" / "Yesterday", short weekday otherwise (prototype
/// dayName). Takes the day itself and the caller's today, never an offset: on an
/// anchored strip `TimelineDay.offset` is days-from-anchor, so feeding it here
/// would label the first day of a September window "Today".
func relativeDayLabel(_ dayStart: Date, _ tz: TimeZone, today: Date) -> String {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = tz
    return switch cal.dateComponents([.day], from: today, to: dayStart).day ?? 0 {
    case 0: String(localized: "Today", comment: "Relative label for the current day.")
    case 1: String(localized: "Tomorrow", comment: "Relative label for the next day.")
    case -1: String(localized: "Yesterday", comment: "Relative label for the previous day.")
    default: shortWeekday(dayStart, tz)
    }
}

// MARK: - Rolling multi-day schedule (prototype tableEl)

enum SchedulePill {
    case high, low, flood, ebb, minFlood, minEbb, slack, eclipse, solarEclipse
}

struct ScheduleEntry: Identifiable {
    let time: Date
    let pill: SchedulePill
    let value: String?       // "6.2 ft" / "3.1 kn"; nil renders as "—"
    let arrowDeg: Double?    // flood/ebb set bearing
    var id: String { "\(time.timeIntervalSince1970)-\(pill)" }

    init(time: Date, pill: SchedulePill, value: String? = nil, arrowDeg: Double? = nil) {
        self.time = time
        self.pill = pill
        self.value = value
        self.arrowDeg = arrowDeg
    }
}

extension ScheduleEntry: Equatable {
    static func == (a: ScheduleEntry, b: ScheduleEntry) -> Bool {
        a.time == b.time && a.pill == b.pill && a.value == b.value && a.arrowDeg == b.arrowDeg
    }
}

/// The window's eclipses as schedule rows: one row each, at the first bite,
/// with the peak in the value column.
///
/// Built here and merged by `ScrubDetailScaffold` rather than by the four
/// detail views: an eclipse is the sky's event, not the station's, so all four
/// kinds of detail get the same row from the one place.
func eclipseEntries(_ tl: TimelineData) -> [ScheduleEntry] {
    let lunar = tl.eclipses
        .filter { tl.scheduleRange.contains($0.start) }
        .map { ScheduleEntry(time: $0.start, pill: .eclipse, value: chartTime($0.peak, tl.tz)) }
    let solar = tl.solarEclipses
        .filter { tl.scheduleRange.contains($0.start) }
        .map { ScheduleEntry(time: $0.start, pill: .solarEclipse, value: chartTime($0.peak, tl.tz)) }
    return lunar + solar
}

/// Day-grouped events list over `Timeline.scheduleRange` — the week hanging off
/// `anchor`, which is why this takes the anchor and `today` separately: day
/// groups key on the first, labels read the second. Dates disclose rows on tap;
/// the row nearest the centerline time is highlighted. The
/// prototype dims nothing for the past — the nearest-row highlight is the time
/// cue. (The prototype's `tableEl` TOP, a flat today+54h, is what
/// `scheduleRange` replaced.)
struct MultiDaySchedule: View {
    let entries: [ScheduleEntry]  // pre-sorted, pre-filtered to the window
    let tz: TimeZone
    /// The window's anchor — day-group offsets are anchor-relative, matching
    /// `TimelineDay.offset`, because that is what `days` is keyed on below.
    let anchor: Date
    /// The caller's today, for the Today/Tomorrow labels only.
    let today: Date
    let days: [TimelineDay]
    let scrubTime: Date
    let onTap: (Date) -> Void
    @State private var expandedOffset: Int? = 0
    @AppStorage(setFormatKey, store: AppGroup.defaults) private var setFormat = "compass"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var groups: [(offset: Int, start: Date, items: [ScheduleEntry])] {
        var out: [(Int, Date, [ScheduleEntry])] = []
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        for e in entries {
            let d0 = cal.startOfDay(for: e.time)
            let off = cal.dateComponents([.day], from: anchor, to: d0).day ?? 0
            if out.last?.1 == d0 { out[out.count - 1].2.append(e) }
            else { out.append((off, d0, [e])) }
        }
        return out
    }

    private var nearestID: String? {
        entries.min { abs($0.time.timeIntervalSince(scrubTime)) < abs($1.time.timeIntervalSince(scrubTime)) }?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(groups, id: \.start) { group in
                let expanded = expandedOffset == group.offset
                if group.start != groups.first?.start {
                    Divider().overlay(Color.white.opacity(0.08))
                }
                VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(relativeDayLabel(group.start, tz, today: today))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(SN.foam.opacity(0.9))
                            Text(monthDay(group.start, tz))
                                .font(.caption2)
                                .foregroundStyle(SN.foam.opacity(0.55))
                                .accessibilityIdentifier("schedule-date-\(Int(group.start.timeIntervalSince1970))")
                        }
                        Spacer(minLength: 0)
                        if !expanded, let day = days.first(where: { $0.offset == group.offset }) {
                            sunTimes(day)
                        }
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(SN.foam.opacity(0.55))
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // A nil animation is the no-motion path: the rows
                        // appear at once rather than sliding open (#602).
                        withAnimation(reduceMotion ? nil : .default) {
                            expandedOffset = expanded ? nil : group.offset
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("schedule-day-d\(group.offset)")
                    .accessibilityValue(expanded
                        ? String(localized: "Expanded", comment: "VoiceOver state for an expanded schedule day.")
                        : String(localized: "Collapsed", comment: "VoiceOver state for a collapsed schedule day."))

                    if expanded {
                        VStack(spacing: 0) {
                            ForEach(group.items) { e in
                                let on = e.id == nearestID
                                // A tap gesture, not a Button: Button press tracking
                                // goes dead in the iPad split layout's detail column
                                // (regular width, below the strip) while gesture
                                // recognizers keep working — same tap for the user.
                                HStack(spacing: 8) {
                                    Text(chartTime(e.time, tz))
                                        .font(.footnote.monospaced())
                                        .foregroundStyle(on ? .white : SN.foam.opacity(0.85))
                                        // The floor keeps shorter localized clocks aligned in one column.
                                        .frame(minWidth: 58, alignment: .leading)
                                        .accessibilityHidden(true)
                                    Spacer()
                                    Text(e.value ?? "—")
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(e.value == nil ? SN.foam.opacity(0.5) : .white)
                                    pillView(e)
                                        // Room for the eclipse label at accessibility sizes.
                                        .frame(minWidth: 120, alignment: .trailing)
                                }
                                .padding(.vertical, 9)
                                .padding(.leading, 14)
                                .padding(.trailing, 14)
                                .background(on ? SN.leaf.opacity(0.13) : .clear)
                                .overlay(alignment: .leading) {
                                    if on { Rectangle().fill(SN.leaf).frame(width: 2) }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { onTap(e.time) }
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(.isButton)
                                .accessibilityIdentifier("schedule-row-d\(group.offset)")
                                .accessibilityValue(chartTime(e.time, tz))
                                if e.id != group.items.last?.id {
                                    Divider().overlay(Color.white.opacity(0.055))
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func sunTimes(_ day: TimelineDay) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Label(day.sunrise.map { chartTime($0, tz) } ?? "—", systemImage: "sunrise")
                .foregroundStyle(SN.sunrise)
                .accessibilityLabel("Sunrise \(day.sunrise.map { chartTime($0, tz) } ?? "—")")
            Label(day.sunset.map { chartTime($0, tz) } ?? "—", systemImage: "sunset")
                .foregroundStyle(SN.sunrise)
                .accessibilityLabel("Sunset \(day.sunset.map { chartTime($0, tz) } ?? "—")")
        }
        .font(.caption2.monospacedDigit())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("day-sun-d\(day.offset)")
    }

    @ViewBuilder
    private func pillView(_ e: ScheduleEntry) -> some View {
        switch e.pill {
        case .high:
            // Keep the arrow outside the translated phrase. The two surfaces
            // sit one above the other on every tide detail, so they use the
            // same direction and the same colour: teal for a high, amber for
            // a low, matching the chart's turn dots.
            // A row and the dot it scrubs to are one event. Flood and ebb below
            // stay on the direction axis, which is a different question.
            HStack(spacing: 3) {
                Image(systemName: "arrow.up")
                    .accessibilityHidden(true)
                Text("High")
            }
                .textCase(.uppercase)
                .font(.caption2.monospaced().weight(.medium)).tracking(0.5)
                .foregroundStyle(SN.navyDeep)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(SN.graphHigh, in: Capsule())
        case .low:
            HStack(spacing: 3) {
                Image(systemName: "arrow.down")
                    .accessibilityHidden(true)
                Text("Low")
            }
                .textCase(.uppercase)
                .font(.caption2.monospaced().weight(.medium)).tracking(0.5)
                .foregroundStyle(SN.navyDeep)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(SN.graphLow, in: Capsule())
        case .flood, .ebb, .minFlood, .minEbb:
            // Direction-first (#59): arrow + cardinal lead, the flood/ebb
            // word demotes to a dimmer label for those who want it. 0.9, not
            // lower: navyDeep at 0.7 over the flood blue is 3.6:1, under
            // WCAG's 4.5 (the platform audit flags it on iPad, where the
            // schedule sits above the fold), and over the ebb amber it is
            // 4.65:1, one rendering away from the same. 0.9 gives 5.2 and 7.1.
            HStack(spacing: 3) {
                if let deg = e.arrowDeg {
                    CompassArrow(deg: deg)
                    Text(formatSet(deg, format: setFormat))
                }
                if e.pill == .minFlood {
                    Text("Minimum flood").opacity(0.9)
                } else if e.pill == .minEbb {
                    Text("Minimum ebb").opacity(0.9)
                } else if e.pill == .flood {
                    Text("Flood").opacity(0.9)
                } else {
                    Text("Ebb").opacity(0.9)
                }
            }
            .textCase(.uppercase)
            .font(.caption2.monospaced().weight(.medium)).tracking(0.5)
            .foregroundStyle(SN.navyDeep)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(e.pill == .flood || e.pill == .minFlood ? SN.rising : SN.falling, in: Capsule())
        case .slack:
            HStack(spacing: 3) {
                Image(systemName: "arrow.right.and.line.vertical.and.arrow.left")
                    .accessibilityHidden(true)
                Text("Slack")
            }
                .textCase(.uppercase)
                .font(.caption2.monospaced().weight(.medium)).tracking(0.5)
                .foregroundStyle(SN.navyDeep)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(SN.go, in: Capsule())
        case .eclipse, .solarEclipse:
            // Copper, and light text on it rather than navy: this is the one
            // row in the list that is not about water. The KIND (partial,
            // total, penumbral) is deliberately absent — the column caps at
            // 100pt for "WSW FLOOD" and "🌘 PENUMBRAL ECLIPSE" does not fit.
            // The kind belongs to the Moon sheet, which has room for it.
            HStack(spacing: 3) {
                if e.pill == .solarEclipse {
                    Image(systemName: "sun.max.fill")
                        .accessibilityHidden(true)
                    Text("Solar Eclipse")
                } else {
                    Text(verbatim: "🌘")
                        .accessibilityHidden(true)
                    Text("Eclipse")
                }
            }
                .textCase(.uppercase)
                .font(.caption2.monospaced().weight(.medium)).tracking(0.5)
                .foregroundStyle(SN.foam)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(SN.umbra, in: Capsule())
        }
    }
}

#if STILLWELL_COMPARISON
// Line styles are repeated in the legend so colour is never the only cue.
struct ComparisonInk {
    let color: Color
    let dash: [CGFloat]
    var stroke: StrokeStyle { StrokeStyle(lineWidth: 2, lineCap: .round, dash: dash) }
    var outline: StrokeStyle { StrokeStyle(lineWidth: 3.5, lineCap: .round, dash: dash) }

    static func style(_ index: Int) -> Self {
        switch index {
        case 0: Self(color: .yellow, dash: [7, 5])
        case 1: Self(color: .white, dash: [1, 5])
        default: Self(color: SN.graphLine, dash: [])
        }
    }
}
#endif
