// Slackwater — GPL v3. The workable sub-threshold window around a slack — shared by the timeline strip and the widget extension.
// Scrubber behavior here is specified in docs/scrubber.md: update the spec in the same change as any visible change.
import Foundation
import SlackwaterKit

/// The boat-specific speed that defines a usable slack window. It is shared
/// with the widget and map, and falls back safely when a stored value is bad.
/// Zero turns the window off: only slack itself is drawn and named (#821).
let defaultSlackThresholdKn = 0.5
let slackThresholdRange = 0.0...10.0
let currentSpeedRampAnchorsKn: [Double] = [0.5, 3, 8, 12]

/// Position on a ramp for `v`: piecewise-linear between `anchors`, which
/// are spaced equally across 0...1, and clamped at both ends. Above the
/// ceiling everything is the top colour — "beyond the top of the scale" is
/// not a distinction worth resolving.
func rampT(_ v: Double, anchors a: [Double]) -> Double {
    let step = 1.0 / Double(a.count - 1)
    if v <= a[0] { return 0 }
    for i in 0..<(a.count - 1) where v <= a[i + 1] {
        return (Double(i) + (v - a[i]) / (a[i + 1] - a[i])) * step
    }
    return 1
}

/// Absolute capability scale shared by the full scrubber and its widget.
/// The same speed must never change colour with station or day.
func widgetSpeedRampT(_ speedKn: Double) -> Double {
    rampT(speedKn, anchors: currentSpeedRampAnchorsKn)
}

/// Rounded to the stepper's tenth first, so 0.3 stepped down three times is off,
/// not −3e-17 kn and the default.
func normalizedSlackThresholdKn(_ value: Double) -> Double {
    let tenth = (value * 10).rounded() / 10
    return slackThresholdRange.contains(tenth) ? tenth : defaultSlackThresholdKn
}

/// The person has turned the slack window off.
func slackWindowIsOff(_ threshold: Double) -> Bool { threshold <= 0 }

/// The dotted lines a measured current draws behind its curve (scrubber §12.3).
enum SlackLines: Equatable {
    /// The reader's slack-window speed, in knots, above and below zero.
    case pair(Double)
    /// Zero, for a reader who turned the slack window off.
    case zero
    /// The curve leaves out cross-flow, so it can sit inside the pair with the water over the speed.
    case hidden

    init(threshold: Double, crossFlow: Bool) {
        self = slackWindowIsOff(threshold) ? .zero : crossFlow ? .hidden : .pair(threshold)
    }

    var pairKn: Double? { if case .pair(let speed) = self { speed } else { nil } }
}

var slackThresholdKn: Double {
    normalizedSlackThresholdKn(AppGroup.defaults.object(forKey: AppGroup.slackWindowSpeedKey) as? Double
                               ?? defaultSlackThresholdKn)
}

/// Slack is the zero instant. The comfort current defines only the window.
func slackCoreThresholdKn(_ windowThreshold: Double) -> Double {
    0
}

/// Keep sampled rotary axis crossings from being presented as true zero-current events.
func currentEventsMatchingWater(_ points: [CurrentPoint], events: [CurrentEvent],
                                station: (any CurrentPredicting)? = nil) -> [CurrentEvent] {
    events.filter { event in
        guard event.kind == .slack, !event.verifiedZero else { return true }
        guard let first = points.first?.time, let last = points.last?.time,
              event.time >= first, event.time <= last else {
            guard let station else { return false }
            return !currentEventsMatchingWater(station, events: [event]).isEmpty
        }
        return readCurrent(at: event.time, timeline: points, events: [event], flood: nil, ebb: nil)?.state == .slack
    }
}

/// Check a predicted slack against the full water vector at the event time.
func currentEventsMatchingWater(_ station: any CurrentPredicting, events: [CurrentEvent]) -> [CurrentEvent] {
    events.filter { event in
        guard event.kind == .slack, !event.verifiedZero else { return true }
        let points = station.speeds(from: event.time, to: event.time.addingTimeInterval(1), step: 1)
        guard !points.isEmpty else { return false }
        return !currentEventsMatchingWater(points, events: [event]).isEmpty
    }
}

/// Full-speed comfort windows from SlackwaterKit, with true slack instants kept separate.
func measureSlacks(_ points: [CurrentPoint], events: [CurrentEvent], threshold: Double)
    -> (windows: [(slack: Date, start: Date, end: Date)], cores: [(slack: Date, start: Date, end: Date)]) {
    guard threshold > 0 else { return ([], []) }
    let windows = currentWindows(points, events: events, threshold: threshold).map { window in
        (slack: window.slackTimes.first ?? window.start, start: window.start, end: window.end)
    }
    return (windows, [])
}

/// Touching windows share a drawn run; a run spanning several slacks names their exact times (current-charts §4).
struct WindowRun: Equatable {
    let start: Date
    let end: Date
    func contains(_ t: Date) -> Bool { start <= t && t <= end }
    /// Half-open: parked on the closing, the water is already leaving slack (scrubber §9.2).
    func holdsSlack(at t: Date) -> Bool { start <= t && t < end }
}

extension WindowRun {
    /// The drawn run for a window SlackwaterKit measured or merged.
    init(_ window: SlackWindow) { self.init(start: window.start, end: window.end) }
}

extension Array where Element == SlackWindow {
    /// The runs to draw, from windows SlackwaterKit's `mergeWindows` joined.
    var runs: [WindowRun] { map(WindowRun.init) }
}

extension WindowRun {
    var centre: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }
    /// From the duration at a surface's scale, so data code agrees with that surface's drawing without a Path.
    func drawsAsDot(pointsPerHour: CGFloat) -> Bool {
        CurveStyle.runDrawsAsDot(width: CGFloat(end.timeIntervalSince(start) / 3600) * pointsPerHour)
    }
    /// The axis prints where the run's mark is: a dot's centre, a stroke's opening (spec §4 rule 7).
    func axisMoment(pointsPerHour: CGFloat) -> Date {
        drawsAsDot(pointsPerHour: pointsPerHour) ? centre : start
    }
}

/// The green a strip or card draws: each slack run, stretched around its
/// centre to `CurveStyle.shortestSlackStroke` when it is shorter, and a run
/// that long at each slack in `bare`. Slack is all lines, never a dot, so it
/// joins its window's blue the way a long run does (#821).
func slackStrokes(cores: [WindowRun], bare: [Date], pointsPerHour: CGFloat) -> [WindowRun] {
    let half = TimeInterval(CurveStyle.shortestSlackStroke / pointsPerHour) * 3600 / 2
    func around(_ t: Date) -> WindowRun { WindowRun(start: t.addingTimeInterval(-half), end: t.addingTimeInterval(half)) }
    return (cores.map { $0.drawsAsDot(pointsPerHour: pointsPerHour) ? around($0.centre) : $0 } + bare.map(around))
        .sorted { $0.start < $1.start }
}

/// The slacks no run covers. Each keeps one mark, a dot at its own instant, so every slack the alerts and the magnet know is drawn and timed.
func bareSlacks(_ slacks: [Date], runs: [WindowRun]) -> [Date] {
    slacks.filter { t in !runs.contains { $0.holdsSlack(at: t) } }
}

/// The reading says Slack inside a slack core, or within a second of a slack no core holds, where the magnet parks on its dot (scrubber §9.2).
func readsSlack(at t: Date, runs cores: [WindowRun], slacks: [Date]) -> Bool {
    cores.contains { $0.holdsSlack(at: t) }
        || bareSlacks(slacks, runs: cores).contains { abs($0.timeIntervalSince(t)) < 1 }
}

/// A continuous window spanning several slacks names each zero, so its off-screen opening cannot hide all the times.
func slackAxisMoments(windows: [WindowRun], cores: [WindowRun], slacks: [Date],
                      pointsPerHour: CGFloat) -> [Date] {
    let drawn = windows.filter { !$0.drawsAsDot(pointsPerHour: pointsPerHour) }
    let marks = cores.map { $0.axisMoment(pointsPerHour: pointsPerHour) } + bareSlacks(slacks, runs: cores)
    let windowTimes = drawn.flatMap { run -> [Date] in
        let zeros = slacks.filter { run.contains($0) }
        return zeros.count > 1 ? zeros : [run.start]
    }
    return (windowTimes + marks.filter { t in !drawn.contains { $0.contains(t) } }).sorted()
}

func sampleEvents(_ samples: [CurrentPoint]) -> [CurrentEvent] {
    let points = samples.filter { !$0.hasUnknownAxis }
    guard points.count > 1 else { return [] }
    let unknownIndices = samples.indices.filter { samples[$0].hasUnknownAxis }
    var events: [CurrentEvent] = []
    var runStart = 0
    var lastNonzeroSign: Int = 0    // +1, -1, or 0 (no nonzero yet)
    var lastWasZero = false         // true if the previous sample was exactly zero

    func closeRun(_ end: Int) {     // [runStart, end] inclusive
        guard runStart <= end else { return }  // no-op when run is empty
        // Collect only nonzero speeds; filter excludes exact-zero samples.
        let nonzeroInRun = points[runStart...end].filter { $0.speed != 0 }
        guard !nonzeroInRun.isEmpty else { return }
        let peak = nonzeroInRun.max { abs($0.speed) < abs($1.speed) }!
        let start = runStart > 0 ? points[runStart - 1].time : samples[0].time
        let finish = end + 1 < points.count ? points[end + 1].time : samples[samples.count - 1].time
        var low = 0, high = unknownIndices.count
        while low < high {
            let middle = (low + high) / 2
            if samples[unknownIndices[middle]].time < start { low = middle + 1 } else { high = middle }
        }
        var cursor = low
        var uncertain = false
        while cursor < unknownIndices.count && samples[unknownIndices[cursor]].time <= finish {
            uncertain = uncertain || samples[unknownIndices[cursor]].magnitude > abs(peak.speed)
            cursor += 1
        }
        guard !uncertain else { return }
        events.append(CurrentEvent(time: peak.time, speed: peak.speed,
                                   kind: peak.speed > 0 ? .maxFlood : .maxEbb))
    }

    for i in 0..<points.count {
        let current = points[i]
        let sign = current.speed > 0 ? 1 : (current.speed < 0 ? -1 : 0)

        if sign == 0 {
            // Exact-zero sample: if preceded by nonzero and not consecutive zeros,
            // this zero IS the slack.
            if lastNonzeroSign != 0 && !lastWasZero {
                closeRun(i - 1)
                events.append(CurrentEvent(time: current.time, speed: 0, kind: .slack))
                runStart = i + 1
            }
            lastWasZero = true
        } else {
            // Nonzero sample
            if lastNonzeroSign != 0 && lastNonzeroSign != sign && !lastWasZero {
                // Sign opposes last nonzero, no zero between: interpolate crossing.
                let prev = points[i - 1]
                let f = abs(prev.speed) / (abs(prev.speed) + abs(current.speed))
                closeRun(i - 1)
                events.append(CurrentEvent(
                    time: prev.time.addingTimeInterval(current.time.timeIntervalSince(prev.time) * f),
                    speed: 0, kind: .slack))
                runStart = i
            }
            lastNonzeroSign = sign
            lastWasZero = false
        }
    }
    closeRun(points.count - 1)
    var boundaryMagnitudes: [Date: Double] = [:]
    let uncertainSpans = unknownIndices.map { index -> ClosedRange<Date> in
        let lower = samples[max(0, index - 1)].time, upper = samples[min(samples.count - 1, index + 1)].time
        boundaryMagnitudes[lower] = max(boundaryMagnitudes[lower] ?? 0, samples[index].magnitude)
        boundaryMagnitudes[upper] = max(boundaryMagnitudes[upper] ?? 0, samples[index].magnitude)
        return lower...upper
    }
    return events.filter { event in
        var low = 0, high = uncertainSpans.count
        while low < high {
            let middle = (low + high) / 2
            if uncertainSpans[middle].lowerBound < event.time { low = middle + 1 } else { high = middle }
        }
        if low > 0 && event.time < uncertainSpans[low - 1].upperBound { return false }
        return event.kind == .slack || (boundaryMagnitudes[event.time] ?? 0) <= abs(event.speed)
    }.sorted { $0.time < $1.time }
}
