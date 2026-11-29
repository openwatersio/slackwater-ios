// Slackwater — GPL v3. Alert rules → dated occurrences, read from the producers the strip already draws (docs/alerts.md §4).
import Almanac
import Foundation
import SlackwaterKit

/// Sample series start on a fixed 10-minute grid, so every reschedule interpolates the same
/// instants and a calendar event keeps its identity from one run to the next.
private func alertSampleGrid(_ t: Date) -> Date {
    Date(timeIntervalSince1970: (t.timeIntervalSince1970 / 600).rounded(.down) * 600)
}

/// Floor alert instants to the precision used in the notification and its calendar identity.
func alertMinute(_ t: Date) -> Date {
    Date(timeIntervalSince1970: (t.timeIntervalSince1970 / 60).rounded(.down) * 60)
}

/// Each time a sampled height series passes `level` in the given direction, linearly
/// interpolated between the two samples that bracket it. A sample exactly on the level
/// counts once, on the pair that arrives at it.
func tideCrossings(_ samples: [(time: Date, height: Double)], level: Double, rising: Bool) -> [Date] {
    guard samples.count > 1 else { return [] }
    var found: [Date] = []
    for i in 0..<(samples.count - 1) {
        let a = samples[i], b = samples[i + 1]
        let crosses = rising ? (a.height < level && b.height >= level)
                             : (a.height > level && b.height <= level)
        guard crosses else { continue }
        let f = (level - a.height) / (b.height - a.height)
        found.append(a.time.addingTimeInterval(b.time.timeIntervalSince(a.time) * f))
    }
    return found
}

/// The opening of every merged slack run, with its close, plus the instant of any slack no run
/// covers (`end == nil`). Series and events are padded 6 h beyond the range so a window
/// straddling either end is whole; the caller clips to the range.
func slackWindowOpenings(_ station: any CurrentPredicting, from: Date, to: Date,
                         threshold: Double) -> [(event: Date, end: Date?, noWindow: Bool, observedThrough: Date?, openingObserved: Bool)] {
    let start = alertSampleGrid(from).addingTimeInterval(-21_600), stop = to.addingTimeInterval(21_600)
    let points = station.speeds(from: start, to: stop, step: 600)
    // A fixed UTC-day search keeps nodal refreshes stable when an alert is rescheduled.
    let predictions = (station as? CurrentStation).map { harmonic in
        harmonic.eventsByDay(from: start, to: stop).filter { $0.time >= start && $0.time <= stop }
    } ?? station.events(from: start, to: stop)
    let events = currentEventsMatchingWater(points, events: predictions, station: station)
    let windows = currentWindows(points, events: events, threshold: threshold)
    let openings: [(event: Date, end: Date?, noWindow: Bool, observedThrough: Date?, openingObserved: Bool)] = windows.compactMap { window in
        if window.start == window.end {
            return window.slackTimes.isEmpty ? nil : (window.start, nil, true, nil, true)
        }
        let closing = window.end == points.last?.time ? nil : window.end
        return (window.start, closing, false, closing == nil ? points.last?.time : nil, window.start != points.first?.time)
    }
    let uncovered: [(event: Date, end: Date?, noWindow: Bool, observedThrough: Date?, openingObserved: Bool)] = events.filter { event in
        event.kind == .slack && !windows.contains { $0.start <= event.time && event.time <= $0.end }
    }.map { (event: $0.time, end: nil, noWindow: true, observedThrough: nil, openingObserved: true) }
    return (openings + uncovered).sorted { $0.event < $1.event }
}

/// One dated event a rule found (docs/alerts.md §4).
struct AlertOccurrence: Equatable, Sendable {
    let ruleID: UUID
    /// The water event itself.
    let event: Date
    /// When a notification fires: `event − lead`.
    let fire: Date
    /// A window's close.
    var end: Date? = nil
    /// A slack no run under the threshold covers.
    var noWindow = false
    /// Tide triggers: the height at the event, metres.
    var heightM: Double? = nil

    var key: String { "\(ruleID.uuidString).\(Int(event.timeIntervalSince1970))" }

    /// The same occurrence with its reminder moved to `fire`.
    func firing(at fire: Date) -> AlertOccurrence {
        AlertOccurrence(ruleID: ruleID, event: event, fire: fire, end: end, noWindow: noWindow, heightM: heightM)
    }
}

/// What copy names: the station and the zone its times read in.
struct AlertPlace: Equatable, Sendable {
    let name: String
    let tz: TimeZone
}

extension WidgetRecord {
    /// Where the sky is read from. A derived gate uses its own position, not its reference port's.
    var alertPosition: (lat: Double, lon: Double) {
        switch self {
        case .tide(let r, _): (r.latitude, r.longitude)
        case .current(let r, _): (r.latitude, r.longitude)
        case .derived(let r): (r.gate.latitude, r.gate.longitude)
        }
    }

    var alertPlace: AlertPlace {
        switch self {
        case .tide(let r, _): AlertPlace(name: r.name, tz: r.tz)
        case .current(let r, _): AlertPlace(name: r.name, tz: r.tz)
        case .derived(let r): AlertPlace(name: r.gate.name, tz: r.gate.tz)
        }
    }
}

func alertSearchSpan(once: Date?, from: Date, to: Date) -> ClosedRange<Date> {
    guard let once else { return from...to }
    let reach: TimeInterval = 21_600
    let lower = max(from.addingTimeInterval(-reach), min(from, once.addingTimeInterval(-reach)))
    let upper = min(to.addingTimeInterval(reach), max(to, once.addingTimeInterval(reach)))
    return lower...upper
}

/// Every occurrence of `rule` at `station` with its event inside `[from, to]`. Pure: the
/// scheduler and the tests are its only callers.
func alertOccurrences(_ rule: AlertRule, station: WidgetStation, position: (lat: Double, lon: Double),
                      from: Date, to: Date, threshold: Double) -> [AlertOccurrence] {
    if rule.currentWindowRule && !rule.currentWindowWasOff && slackWindowIsOff(threshold) { return [] }
    var found: [(event: Date, end: Date?, noWindow: Bool, heightM: Double?)]
    var observedThrough: [Date: Date] = [:]
    var unobservedOpenings: Set<Date> = []
    let search = alertSearchSpan(once: rule.once, from: from, to: to)
    let searchFrom = search.lowerBound, searchTo = search.upperBound

    switch (rule.trigger, station) {
    case (.slackWindowOpens, .current(let s, _, _)):
        let openings = slackWindowOpenings(s, from: searchFrom, to: searchTo, threshold: threshold)
        unobservedOpenings = Set(openings.filter { !$0.openingObserved }.map { alertMinute($0.event) })
        observedThrough = Dictionary(openings.compactMap { opening in
            opening.observedThrough.map { (alertMinute(opening.event), $0) }
        }, uniquingKeysWith: max)
        found = openings.map { (event: $0.event, end: $0.end, noWindow: $0.noWindow, heightM: nil) }
    case (.currentPeak(let flood), .current(let s, _, _)):
        found = s.events(from: searchFrom, to: searchTo)
            .filter { $0.kind == (flood ? .maxFlood : .maxEbb) }
            .map { (event: $0.time, end: nil, noWindow: false, heightM: nil) }
    case (.slack, .derived(let g, _, _)):
        found = g.slacks(from: searchFrom, to: searchTo)
            .map { (event: $0.time, end: nil, noWindow: false, heightM: nil) }
    case (.tideExtreme(let high, let ofDay), .tide(let s, let tz, _)):
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        // A day's rank needs the whole station day, 23 to 25 hours long, so that query runs
        // midnight to midnight. The plain query stays as asked.
        let span = ofDay == true
            ? cal.startOfDay(for: searchFrom)...(cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: searchTo)) ?? searchTo)
            : searchFrom...searchTo
        var extremes = s.extremes(from: span.lowerBound, to: span.upperBound)
            .filter { $0.kind == (high ? .high : .low) }
        if ofDay == true {
            extremes = Dictionary(grouping: extremes, by: { cal.startOfDay(for: $0.time) }).values
                .compactMap { $0.max { high ? $0.height < $1.height : $0.height > $1.height } }
                .sorted { $0.time < $1.time }
        }
        found = extremes.map { (event: $0.time, end: nil, noWindow: false, heightM: $0.height) }
    case (.tideCrossing(let level, let rising), .tide(let s, _, _)):
        let samples = s.heights(from: alertSampleGrid(searchFrom), to: searchTo, step: 600).map { (time: $0.time, height: $0.height) }
        found = tideCrossings(samples, level: level, rising: rising)
            .map { (event: $0, end: nil, noWindow: false, heightM: level) }
    case (.eclipse, _):
        guard let observer = try? Observer(latitudeDeg: position.lat, longitudeDeg: position.lon) else { return [] }
        found = visibleEclipses(from: searchFrom, to: searchTo, observer: observer)
            .map { (event: $0.start, end: nil, noWindow: false, heightM: nil) }
    default:
        // The trigger doesn't apply to this kind of station (spec §8).
        return []
    }

    found = found.map { (event: alertMinute($0.event), end: $0.end.map(alertMinute), noWindow: $0.noWindow, heightM: $0.heightM) }
    if let once = rule.once {
        // Prefer the window containing the pressed instant; another opening can be closer
        // than the start of a long window. Other triggers use the nearest event.
        let minute = alertMinute(once)
        let distance = { (o: (event: Date, end: Date?, noWindow: Bool, heightM: Double?)) in
            abs(o.event.timeIntervalSince(minute))
        }
        let containing = rule.trigger == .slackWindowOpens
            ? found.first { $0.event <= minute && ($0.end ?? observedThrough[$0.event]).map { minute <= $0 } == true } : nil
        let nextWindow = rule.trigger == .slackWindowOpens && !slackWindowIsOff(threshold)
            ? found.filter { $0.event >= minute }.min(by: { $0.event < $1.event }) : nil
        let nearest = found.min(by: { distance($0) < distance($1) })
        let candidate = rule.trigger == .slackWindowOpens && !slackWindowIsOff(threshold)
            ? containing ?? nextWindow : nearest
        if let selected = candidate,
           containing != nil || distance(selected) <= 6 * 3600 {
            found = [selected]
        } else {
            found = []
        }
    }
    found = found.filter { $0.event >= from && $0.event <= to && !unobservedOpenings.contains($0.event) }
    if let sun = rule.sun {
        let spans = sunWindowSpans(sun, from: from, to: to, lat: position.lat, lon: position.lon)
        found = found.filter { f in spans.contains { $0.contains(f.event) } }
    }
    return found.map {
        AlertOccurrence(ruleID: rule.id, event: $0.event, fire: $0.event.addingTimeInterval(-rule.lead),
                        end: $0.end, noWindow: $0.noWindow, heightM: $0.heightM)
    }
}

/// Once rules expire after both the selected moment and its resolved event have passed.
func expiredRules(_ rules: [AlertRule], now: Date, occurrences: [AlertOccurrence] = []) -> [UUID] {
    let upcoming = Set(occurrences.filter { $0.event >= now }.map(\.ruleID))
    return rules.filter { ($0.once ?? .distantFuture) < now && !upcoming.contains($0.id) }.map(\.id)
}

func expiredUnchangedRules(_ snapshot: [AlertRule], current: [AlertRule], now: Date,
                           occurrences: [AlertOccurrence], unresolved: Set<UUID> = [],
                           noSlack: Set<UUID> = [], heldWindows: Set<UUID> = [],
                           activeWindows: Set<UUID> = []) -> [UUID] {
    let unchanged = snapshot.filter { rule in
        current.contains(rule)
            && !(!rule.enabled && rule.currentWindowRule && rule.once.map { $0.addingTimeInterval(21_600) >= now } == true)
            && !activeWindows.contains(rule.id)
            && !(rule.slackNeedsReview == true && rule.once.map { $0.addingTimeInterval(21_600) >= now } == true)
            && !(noSlack.contains(rule.id) && rule.once.map { $0.addingTimeInterval(21_600) >= now } == true)
            && !(heldWindows.contains(rule.id) && rule.once.map { $0.addingTimeInterval(21_600) >= now } == true)
            && !(unresolved.contains(rule.id) && rule.once.map {
                $0.addingTimeInterval(21_600) >= now
            } == true)
    }
    return expiredRules(unchanged, now: now, occurrences: occurrences)
}
